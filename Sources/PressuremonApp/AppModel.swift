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
    let preferences: PreferencesStore
    let client = NetdataClient()
    let discovery = DiscoveryService()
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

    init() {
        let store = PreferencesStore()
        preferences = store
        hiddenHostIDs = store.hiddenHostIDs
        onboarding = !store.onboardingComplete
        setupState = OnboardingState(launchAtLogin: Self.isLaunchAtLoginEnabled())
        setupState.selectedCandidateID = store.selectedParentURL?.absoluteString
    }

    func refresh() async {
        await startRefresh().value
    }

    @discardableResult
    func startRefresh() -> Task<Void, Never> {
        cancelRefresh()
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
            }
        }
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
        startRefresh()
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
        if snapshot.hosts.isEmpty {
            startRefresh()
        }
    }

    func openOnboarding() {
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
        guard onboarding else { return }
        if preferences.onboardingComplete {
            closeOnboarding()
        } else {
            cancelRefresh()
            cancelManualProbeTask()
        }
    }

    func handlePopoverOpened() {
        if onboarding, setupState.phase != .manual, !isRefreshing, !setupState.discoveryFinished {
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
