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
    private let fetchFleet: FetchFleet
    private let fetchDrilldown: FetchDrilldown
    private let tailscalePeers: FetchPeers
    private let pollInterval: Duration
    private var isPopoverOpen = false
    private var pollingTask: Task<Void, Never>?
    private var pollingGeneration = 0
    private var peerCache: PeerCache?
    private var timer: Timer?
    private var refreshTask: Task<Void, Never>?
    private var refreshGeneration = 0
    private var drilldownTasks: [String: Task<Void, Never>] = [:]
    private var drilldownTokens: [String: UUID] = [:]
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
        self.pollInterval = pollInterval
        hiddenHostIDs = preferences.hiddenHostIDs
        onboarding = !preferences.onboardingComplete
        setupState = OnboardingState(launchAtLogin: Self.isLaunchAtLoginEnabled())
        setupState.selectedCandidateID = preferences.selectedParentURL?.absoluteString
    }

    func refresh() async {
        peerCache = nil
        let refresh = startRefresh()
        startPolling(after: refresh)
        await refresh.value
    }

    @discardableResult
    func startRefresh() -> Task<Void, Never> {
        if let refreshTask {
            return refreshTask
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
            }
        }
        if onboarding {
            await performDiscovery(generation: generation)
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
        clearManualProbe()
        preferences.selectedParentURL = candidate.baseURL
        preferences.onboardingComplete = true
        onboarding = false
        lastError = nil
        if sameServer {
            if let expandedID {
                let isVisible = snapshot.hosts.contains {
                    $0.id == expandedID && !isHidden(id: $0.id, nodeName: $0.nodeName)
                }
                if !isVisible {
                    self.expandedID = nil
                    cancelDrilldown(expandedID)
                }
            }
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
                guard let self, !self.isPopoverOpen, !self.onboarding else { return }
                self.startRefresh()
            }
        }
    }

    func toggleExpanded(_ id: String) {
        if expandedID == id {
            expandedID = nil
            cancelDrilldown(id)
            return
        }
        guard let host = snapshot.hosts.first(where: { $0.id == id }) else { return }
        if let expandedID {
            cancelDrilldown(expandedID)
        }
        expandedID = id
        drilldownErrors[id] = nil
        startDrilldown(for: host)
    }

    private func cancelRefresh() {
        refreshGeneration += 1
        refreshTask?.cancel()
        refreshTask = nil
        isRefreshing = false
    }

    func closeOnboarding() {
        clearManualProbe()
        cancelRefresh()
        onboarding = false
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
            peerCache = nil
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

private struct PeerCache {
    let peers: [TailscalePeer]
    let fetchedAt: ContinuousClock.Instant

    var isExpired: Bool {
        fetchedAt.duration(to: .now) > .seconds(60)
    }
}

private extension AppModel {
    func startPolling(after refresh: Task<Void, Never>) {
        stopPolling()
        guard isPopoverOpen, !onboarding else { return }
        let generation = pollingGeneration
        pollingTask = Task { await poll(after: refresh, generation: generation) }
    }

    func stopPolling() {
        pollingGeneration += 1
        pollingTask?.cancel()
        pollingTask = nil
    }

    func poll(after initialRefresh: Task<Void, Never>, generation: Int) async {
        var refresh = initialRefresh
        while true {
            await refresh.value
            try? await Task.sleep(for: pollInterval)
            guard generation == pollingGeneration, !Task.isCancelled else { return }
            refresh = startRefresh()
        }
    }

    func currentPeers() async -> [TailscalePeer] {
        if let peerCache, !peerCache.isExpired {
            return peerCache.peers
        }
        let peers = await tailscalePeers()
        if !Task.isCancelled {
            peerCache = PeerCache(peers: peers, fetchedAt: .now)
        }
        return peers
    }

    func refreshExpandedDrawer(with snapshot: FleetSnapshot) {
        guard let expandedID else { return }
        if let host = snapshot.hosts.first(where: { $0.id == expandedID }) {
            startDrilldown(for: host)
        } else {
            self.expandedID = nil
            cancelDrilldown(expandedID)
        }
    }

    func startDrilldown(for host: HostTelemetry) {
        let id = host.id
        guard drilldownTasks[id] == nil, let parent = preferences.selectedParentURL else { return }
        let token = UUID()
        drilldownTokens[id] = token
        loadingIDs.insert(id)
        let task = Task { [weak self, fetchDrilldown] in
            do {
                let result = try await fetchDrilldown(parent, host)
                guard !Task.isCancelled, let self else { return }
                applyDrilldown(result, for: id, token: token)
            } catch {
                guard !Task.isCancelled, let self else { return }
                applyDrilldownError(error.localizedDescription, for: id, token: token)
            }
        }
        drilldownTasks[id] = task
    }

    func applyDrilldown(_ result: HostDrilldown, for id: String, token: UUID) {
        guard drilldownTokens[id] == token, !Task.isCancelled else { return }
        drilldowns[id] = result
        drilldownErrors[id] = nil
        loadingIDs.remove(id)
        drilldownTasks[id] = nil
    }

    func applyDrilldownError(_ message: String, for id: String, token: UUID) {
        guard drilldownTokens[id] == token, !Task.isCancelled else { return }
        drilldownErrors[id] = message
        loadingIDs.remove(id)
        drilldownTasks[id] = nil
    }

    func cancelDrilldown(_ id: String) {
        drilldownTasks[id]?.cancel()
        drilldownTasks[id] = nil
        drilldownTokens[id] = nil
        loadingIDs.remove(id)
    }

    func cancelAllDrilldowns() {
        for task in drilldownTasks.values {
            task.cancel()
        }
        drilldownTasks = [:]
        drilldownTokens = [:]
    }
}
