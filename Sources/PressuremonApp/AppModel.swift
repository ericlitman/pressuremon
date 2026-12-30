import Foundation
import PressuremonKit
import ServiceManagement
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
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
    private let preferences: PreferencesStore
    private let client = NetdataClient()
    private let discovery = DiscoveryService()
    private var timer: Timer?
    private var refreshTask: Task<Void, Never>?
    private var refreshGeneration = 0
    private var drilldownTasks: [String: Task<Void, Never>] = [:]
    private var drilldownTokens: [String: UUID] = [:]
    private var manualProbeTask: Task<Void, Never>?
    private var userSelectedCandidate = false

    init() {
        let store = PreferencesStore()
        preferences = store
        hiddenHostIDs = store.hiddenHostIDs
        onboarding = !store.onboardingComplete
        setupState = OnboardingState(launchAtLogin: Self.isLaunchAtLoginEnabled())
        setupState.selectedCandidateID = store.selectedParentURL?.absoluteString
    }

    func refresh() async {
        refreshGeneration += 1
        let generation = refreshGeneration
        refreshTask?.cancel()
        let task = Task { [weak self] () in
            guard let self else { return }
            await performRefresh(generation: generation)
        }
        refreshTask = task
        await task.value
        if refreshGeneration == generation {
            refreshTask = nil
        }
    }

    private func performRefresh(generation: Int) async {
        isRefreshing = true
        defer {
            if refreshGeneration == generation {
                isRefreshing = false
            }
        }
        guard !Task.isCancelled else { return }
        if onboarding {
            await performDiscovery(generation: generation)
            return
        }
        guard let parent = preferences.selectedParentURL else { return }
        do {
            let peers = await discovery.tailscalePeers()
            let updated = try await client.fetchFleet(
                parent: parent,
                priorHistory: snapshot.history,
                tailscalePeers: peers
            )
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

    private func isCurrent(_ generation: Int) -> Bool {
        generation == refreshGeneration && !Task.isCancelled
    }

    func startMonitoring(_ candidate: DiscoveryCandidate) {
        cancelRefresh()
        clearManualProbe()
        cancelAllDrilldowns()
        preferences.selectedParentURL = candidate.baseURL
        preferences.onboardingComplete = true
        onboarding = false
        snapshot = FleetSnapshot()
        expandedID = nil
        drilldowns = [:]
        drilldownErrors = [:]
        loadingIDs = []
        lastUpdated = nil
        lastError = nil
        Task { await refresh() }
    }

    func setTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.onboarding else { return }
                await self.refresh()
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
    }

    func openOnboarding() {
        setupState.launchAtLogin = Self.isLaunchAtLoginEnabled()
        lastError = nil
        onboarding = true
        Task { await refresh() }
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

private extension AppModel {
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
        guard let parent = preferences.selectedParentURL else { return }
        drilldownTasks[id]?.cancel()
        let token = UUID()
        drilldownTokens[id] = token
        drilldownErrors[id] = nil
        loadingIDs.insert(id)
        let task = Task { [weak self] in
            do {
                let result = try await self?.client.fetchDrilldown(parent: parent, host: host)
                guard !Task.isCancelled, let self, let result else { return }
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

extension AppModel {
    var selectedCandidate: DiscoveryCandidate? {
        setupState.candidates.first { $0.id == setupState.selectedCandidateID }
    }

    private func performDiscovery(generation: Int) async {
        setupState.phase = .discovering
        setupState.candidates = []
        setupState.localProbe = .probing
        setupState.tailscaleProbe = .probing
        setupState.discoveryFinished = false
        userSelectedCandidate = false
        async let saved: Void = probeSaved(generation: generation)
        async let local: Void = probeLocal(generation: generation)
        async let tailscale: Void = probeTailscale(generation: generation)
        _ = await (saved, local, tailscale)
        guard isCurrent(generation) else { return }
        setupState.discoveryFinished = true
    }

    func selectCandidate(_ id: String?) {
        userSelectedCandidate = true
        setupState.selectedCandidateID = id
    }

    private func probeSaved(generation: Int) async {
        guard let saved = preferences.selectedParentURL,
              saved != DiscoveryService.localURL else { return }
        let candidates = await discovery.probe([saved])
        guard isCurrent(generation) else { return }
        mergeDiscovered(candidates)
    }

    private func probeLocal(generation: Int) async {
        let candidate = await discovery.probeLocal()
        guard isCurrent(generation) else { return }
        setupState.localProbe = candidate.map { .found($0.discoveredHosts.count) } ?? .none
        if let candidate {
            mergeDiscovered([candidate])
        }
    }

    private func probeTailscale(generation: Int) async {
        let result = await discovery.probeTailscale()
        guard isCurrent(generation) else { return }
        let servers = Set(result.candidates.map(\.baseURL.host))
        setupState.tailscaleProbe = if !result.isAvailable {
            .unavailable
        } else if servers.isEmpty {
            .none
        } else {
            .found(servers.count)
        }
        mergeDiscovered(result.candidates)
    }

    private func mergeDiscovered(_ incoming: [DiscoveryCandidate]) {
        guard !incoming.isEmpty else { return }
        let existing = setupState.candidates.filter { candidate in
            !incoming.contains { $0.id == candidate.id }
        }
        do {
            setupState.candidates = try discovery.rank(incoming + existing)
        } catch {
            lastError = error.localizedDescription
            return
        }
        if !userSelectedCandidate {
            let saved = setupState.candidates.first { $0.baseURL == preferences.selectedParentURL }
            setupState.selectedCandidateID = (saved ?? setupState.candidates.first)?.id
        }
        if setupState.phase == .discovering {
            setupState.phase = .ready
        }
    }

    func clearManualProbe() {
        manualProbeTask?.cancel()
        manualProbeTask = nil
        setupState.isProbingManual = false
        setupState.manualError = nil
        setupState.manualProbedCandidate = nil
    }

    func probeManualServer() {
        clearManualProbe()
        let url: URL
        switch NetdataURLParser.parse(setupState.manualURL) {
        case let .success(parsed): url = parsed
        case let .failure(error):
            setupState.manualError = error.localizedDescription
            return
        }
        setupState.isProbingManual = true
        manualProbeTask = Task {
            let summary = try? await client.nodeSummary(at: url)
            guard !Task.isCancelled else { return }
            setupState.isProbingManual = false
            guard let summary else {
                setupState.manualError = "Can’t reach Netdata at \(url.absoluteString)."
                return
            }
            guard !summary.discoveredHosts.isEmpty else {
                setupState.manualError = "No hosts found on Netdata at \(url.absoluteString)."
                return
            }
            setupState.manualProbedCandidate = DiscoveryCandidate(baseURL: url, summary: summary)
        }
    }

    func connectManualCandidate() {
        guard let candidate = setupState.manualProbedCandidate else { return }
        setupState.candidates.removeAll { $0.id == candidate.id }
        setupState.candidates.append(candidate)
        selectCandidate(candidate.id)
        setupState.manualURL = ""
        backFromManual()
    }

    func backFromManual() {
        clearManualProbe()
        setupState.phase = setupState.candidates.isEmpty ? .discovering : .ready
    }

    func isHidden(id: String, nodeName: String) -> Bool {
        hiddenHostIDs.contains(id) || hiddenHostIDs.contains(nodeName)
    }

    func setHostIncluded(_ host: DiscoveredHost, _ included: Bool) {
        setHosts([host], included: included)
    }

    func selectAllHosts(for candidate: DiscoveryCandidate) {
        setHosts(candidate.discoveredHosts, included: true)
    }

    func selectNoHosts(for candidate: DiscoveryCandidate) {
        setHosts(candidate.discoveredHosts, included: false)
    }

    private func setHosts(_ hosts: [DiscoveredHost], included: Bool) {
        for host in hosts {
            hiddenHostIDs.remove(host.nodeName)
            if included {
                hiddenHostIDs.remove(host.id)
            } else {
                hiddenHostIDs.insert(host.id)
            }
        }
        preferences.hiddenHostIDs = hiddenHostIDs
    }
}
