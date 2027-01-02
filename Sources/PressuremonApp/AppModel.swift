import Foundation
import PressuremonKit
import ServiceManagement
import SwiftUI
import UserNotifications

@MainActor
final class AppModel: ObservableObject {
    typealias FetchFleet = @Sendable (URL, [String: [Double]], [TailscalePeer]) async throws
        -> FleetSnapshot
    typealias FetchDrilldown = @Sendable (URL, HostTelemetry) async throws -> HostDrilldown
    typealias FetchPeers = @Sendable () async -> [TailscalePeer]

    @Published var snapshot = FleetSnapshot()
    @Published var drilldowns: [String: HostDrilldown] = [:]
    @Published var drilldownErrors: [String: String] = [:]
    @Published var expandedID: String?
    @Published var loadingIDs: Set<String> = []
    @Published var isRefreshing = false
    @Published var lastError: String?
    @Published var lastUpdated: Date?
    @Published var hiddenHostIDs: Set<String>
    @Published var onboarding: Bool
    @Published var showingSettings = false
    @Published var showingT3 = false
    @Published var setupState: OnboardingState
    @Published var notificationsEnabled: Bool
    @Published var notificationAuthorization: UNAuthorizationStatus = .notDetermined
    @Published var mutedNotifications: [MutedNotification]
    let t3Sessions: T3SessionsModel
    let preferences: PreferencesStore
    let client: NetdataClient
    let discovery: DiscoveryService
    let fetchFleet: FetchFleet
    let fetchDrilldown: FetchDrilldown
    let tailscalePeers: FetchPeers
    let runDiscovery: (@MainActor (Int) async -> Void)?
    let pollInterval: Duration
    let notificationClient: any NotificationClient
    let loginService: any LoginService
    let updater: UpdaterController?
    var notificationEnableTask: Task<Void, Never>?
    var notificationRequestPending = false
    var redStateTracker: RedStateTracker
    var pendingExpandHostID: String?
    var isPopoverOpen = false
    var pollingTask: Task<Void, Never>?
    var pollingGeneration = 0
    var peerCache: PeerCache?
    var peerCacheGeneration = 0
    var stalledRefreshGeneration: Int?
    var timer: Timer?
    var refreshTask: Task<Void, Never>?
    var refreshGeneration = 0
    var drilldownTasks: [String: Task<Void, Never>] = [:]
    var drilldownTokens: [String: UUID] = [:]
    var manualProbeTask: Task<Void, Never>?
    var userSelectedCandidate = false
    var tailscaleProbeHosts: Set<String> = []
    var verifiedCandidateIDs: Set<String> = []
    var manualCandidateIDs: Set<String> = []

    init(
        preferences: PreferencesStore = PreferencesStore(),
        fetchFleet: FetchFleet? = nil,
        fetchDrilldown: FetchDrilldown? = nil,
        tailscalePeers: FetchPeers? = nil,
        runDiscovery: (@MainActor (Int) async -> Void)? = nil,
        pollInterval: Duration = .seconds(5),
        notificationClient: (any NotificationClient)? = nil,
        loginService: any LoginService,
        updater: UpdaterController? = nil
    ) {
        let client = NetdataClient()
        let discovery = DiscoveryService()
        t3Sessions = T3SessionsModel(preferences: preferences)
        self.preferences = preferences
        self.client = client
        self.discovery = discovery
        self.fetchFleet = fetchFleet ?? { parent, history, peers in
            try await client.fetchFleet(
                parent: parent, priorHistory: history, tailscalePeers: peers
            )
        }
        self.fetchDrilldown = fetchDrilldown ?? { parent, host in
            try await client.fetchDrilldown(parent: parent, host: host)
        }
        self.tailscalePeers = tailscalePeers ?? discovery.tailscalePeers
        self.runDiscovery = runDiscovery
        self.pollInterval = pollInterval
        self.notificationClient = notificationClient ?? (
            UserNotificationClient.isBundledApp
                ? UserNotificationClient() : NoopNotificationClient()
        )
        self.loginService = loginService
        self.updater = updater
        notificationsEnabled = preferences.notificationsEnabled
        mutedNotifications = preferences.mutedNotifications
        redStateTracker = RedStateTracker(persistedConditions: preferences.redNotificationState)
        hiddenHostIDs = preferences.hiddenHostIDs
        let needsSetup = !preferences.onboardingComplete
        onboarding = needsSetup
        setupState = OnboardingState(
            launchAtLogin: needsSetup
                ? preferences.launchAtLoginAfterSetup : loginService.status == .enabled
        )
        setupState.selectedCandidateID = preferences.selectedParentURL?.absoluteString
    }

    var isShowingSetup: Bool {
        onboarding || showingSettings
    }

    func refresh() async {
        invalidatePeerCache()
        let refresh = startRefresh()
        startPolling(after: refresh)
        await refresh.value
    }

    @discardableResult
    func startRefresh() -> Task<Void, Never> {
        if let refreshTask {
            return refreshTask
        }
        guard isShowingSetup || preferences.selectedParentURL != nil else {
            return Task {}
        }
        isRefreshing = true
        let generation = refreshGeneration
        let task = Task { await performRefresh(generation: generation) }
        refreshTask = task
        return task
    }

    private func performRefresh(generation: Int) async {
        guard isCurrent(generation) else { return }
        defer {
            if refreshGeneration == generation {
                isRefreshing = false
                refreshTask = nil
                stalledRefreshGeneration = nil
            }
        }
        if isShowingSetup {
            if let runDiscovery {
                await runDiscovery(generation)
            } else {
                await performDiscovery(generation: generation)
            }
            return
        }
        guard let parent = preferences.selectedParentURL else { return }
        if notificationsEnabled {
            refreshNotificationAuthorization()
        }
        do {
            let peers = await currentPeers()
            let updated = try await fetchFleet(parent, snapshot.history, peers)
            guard isCurrent(generation) else { return }
            snapshot = updated
            lastUpdated = updated.collectedAt
            lastError = nil
            refreshExpandedDrawer(with: updated)
            resolvePendingExpansion()
            await evaluateNotifications(for: updated)
        } catch {
            guard isCurrent(generation) else { return }
            clearPendingNotifications()
            lastError = error.localizedDescription
        }
    }

    func isCurrent(_ generation: Int) -> Bool {
        generation == refreshGeneration && !Task.isCancelled
    }

    func startMonitoring(_ candidate: DiscoveryCandidate) {
        cancelRefresh()
        clearManualProbe()
        applySelectedServer(candidate)
        onboarding = false
        refreshNotificationAuthorization(requestIfNeeded: true)
        startPolling(after: startRefresh())
    }

    var backgroundTimerInterval: TimeInterval {
        !isPopoverOpen && isNotificationMonitoringActive ? 60 : 300
    }

    func setTimer() {
        let interval = backgroundTimerInterval
        guard timer?.timeInterval != interval else { return }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.handleBackgroundTimerTick()
            }
        }
    }

    func cancelRefresh() {
        refreshGeneration += 1
        refreshTask?.cancel()
        refreshTask = nil
        isRefreshing = false
        stalledRefreshGeneration = nil
    }

    func handlePopoverClosed() {
        isPopoverOpen = false
        setTimer()
        stopPolling()
        if showingSettings {
            closeSettings()
        } else if onboarding {
            if preferences.onboardingComplete {
                closeOnboarding()
            } else {
                cancelRefresh()
                cancelManualProbeTask()
            }
        }
    }

    func handlePopoverOpened() {
        isPopoverOpen = true
        setTimer()
        refreshNotificationAuthorization(requestIfNeeded: !isShowingSetup)
        guard isShowingSetup else {
            guard preferences.selectedParentURL != nil else { return }
            invalidatePeerCache()
            startPolling(after: startRefresh())
            return
        }
        if setupState.phase != .manual, !isRefreshing, !setupState.discoveryFinished {
            startRefresh()
        }
    }
}
