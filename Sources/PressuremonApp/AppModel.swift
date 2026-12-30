import Foundation
import PressuremonKit
import ServiceManagement
import SwiftUI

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
    @Published var setupState: OnboardingState
    let preferences: PreferencesStore
    let client: NetdataClient
    let discovery: DiscoveryService
    let fetchFleet: FetchFleet
    let fetchDrilldown: FetchDrilldown
    let tailscalePeers: FetchPeers
    let runDiscovery: (@MainActor (Int) async -> Void)?
    let pollInterval: Duration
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
    var discoveredCandidateIDs: Set<String> = []
    var manualCandidateIDs: Set<String> = []

    init(
        preferences: PreferencesStore = PreferencesStore(),
        fetchFleet: FetchFleet? = nil,
        fetchDrilldown: FetchDrilldown? = nil,
        tailscalePeers: FetchPeers? = nil,
        runDiscovery: (@MainActor (Int) async -> Void)? = nil,
        pollInterval: Duration = .seconds(5)
    ) {
        let client = NetdataClient()
        let discovery = DiscoveryService()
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
        hiddenHostIDs = preferences.hiddenHostIDs
        onboarding = !preferences.onboardingComplete
        setupState = OnboardingState(launchAtLogin: Self.isLaunchAtLoginEnabled())
        setupState.selectedCandidateID = preferences.selectedParentURL?.absoluteString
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
        guard onboarding || preferences.selectedParentURL != nil else {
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
        if onboarding {
            if let runDiscovery {
                await runDiscovery(generation)
            } else {
                await performDiscovery(generation: generation)
            }
            return
        }
        guard let parent = preferences.selectedParentURL else { return }
        do {
            let peers = await currentPeers()
            let updated = try await fetchFleet(parent, snapshot.history, peers)
            guard isCurrent(generation) else { return }
            snapshot = updated
            lastUpdated = updated.collectedAt
            lastError = nil
            refreshExpandedDrawer(with: updated)
        } catch {
            guard isCurrent(generation) else { return }
            lastError = error.localizedDescription
        }
    }

    func isCurrent(_ generation: Int) -> Bool {
        generation == refreshGeneration && !Task.isCancelled
    }

    func startMonitoring(_ candidate: DiscoveryCandidate) {
        let sameServer = preferences.selectedParentURL == candidate.baseURL
            && !snapshot.hosts.isEmpty
        cancelRefresh()
        invalidatePeerCache()
        clearManualProbe()
        preferences.selectedParentURL = candidate.baseURL
        preferences.onboardingComplete = true
        onboarding = false
        lastError = nil
        if sameServer {
            collapseExpandedIfHidden()
        } else {
            cancelAllDrilldowns()
            snapshot = FleetSnapshot()
            expandedID = nil
            drilldowns = [:]
            drilldownErrors = [:]
            loadingIDs = []
            lastUpdated = nil
        }
        startPolling(after: startRefresh())
    }

    func setTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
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

    func closeOnboarding() {
        clearManualProbe()
        cancelRefresh()
        onboarding = false
        guard preferences.selectedParentURL != nil else { return }
        if isPopoverOpen || snapshot.hosts.isEmpty {
            startPolling(after: startRefresh())
        }
    }

    func openOnboarding() {
        stopPolling()
        cancelRefresh()
        clearManualProbe()
        userSelectedCandidate = false
        manualCandidateIDs = []
        lastError = nil
        setupState.launchAtLogin = Self.isLaunchAtLoginEnabled()
        if let saved = preferences.selectedParentURL, !snapshot.hosts.isEmpty {
            let seed = DiscoveryCandidate(baseURL: saved, snapshot: snapshot)
            setupState.candidates = [seed]
            setupState.selectedCandidateID = seed.id
            setupState.phase = .ready
        } else {
            setupState.candidates = []
            setupState.selectedCandidateID = nil
            setupState.phase = .discovering
        }
        onboarding = true
        startRefresh()
    }

    func handlePopoverClosed() {
        isPopoverOpen = false
        stopPolling()
        guard onboarding else { return }
        if preferences.onboardingComplete {
            closeOnboarding()
        } else {
            cancelRefresh()
            cancelManualProbeTask()
        }
    }

    func handlePopoverOpened() {
        isPopoverOpen = true
        guard onboarding else {
            guard preferences.selectedParentURL != nil else { return }
            invalidatePeerCache()
            startPolling(after: startRefresh())
            return
        }
        if setupState.phase != .manual, !isRefreshing, !setupState.discoveryFinished {
            startRefresh()
        }
    }

    private static func isLaunchAtLoginEnabled() -> Bool {
        SMAppService.mainApp.status == .enabled
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            let service = SMAppService.mainApp
            if enabled {
                try service.register()
            } else {
                try service.unregister()
            }
            setupState.launchAtLogin = service.status == .enabled
            lastError = nil
        } catch {
            lastError = error.localizedDescription
            setupState.launchAtLogin = Self.isLaunchAtLoginEnabled()
        }
    }
}
