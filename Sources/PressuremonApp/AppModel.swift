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
    private var manualConnectTask: Task<Void, Never>?

    init() {
        let store = PreferencesStore()
        preferences = store
        hiddenHostIDs = store.hiddenHostIDs
        onboarding = !store.onboardingComplete
        if #available(macOS 13.0, *) {
            setupState = OnboardingState(launchAtLogin: SMAppService.mainApp.status == .enabled)
        } else {
            setupState = OnboardingState()
        }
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
            setupState.phase = .discovering
            do {
                let candidates = try await discovery.discover()
                guard isCurrent(generation) else { return }
                setupState.candidates = candidates
                setupState.phase = candidates.isEmpty ? .manual : .ready
            } catch {
                guard isCurrent(generation) else { return }
                setupState.phase = .manual
                lastError = error.localizedDescription
            }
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
        cancelManualConnection()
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

    func expand(_ host: HostTelemetry) {
        let id = host.id
        if expandedID == id {
            expandedID = nil
            cancelDrilldown(id)
            return
        }
        if let expandedID {
            cancelDrilldown(expandedID)
        }
        withAnimation(.easeInOut(duration: 0.2)) { expandedID = id }
        startDrilldown(for: host)
    }

    private func cancelRefresh() {
        refreshGeneration += 1
        refreshTask?.cancel()
        refreshTask = nil
        isRefreshing = false
    }

    func cancelManualConnection() {
        manualConnectTask?.cancel()
        manualConnectTask = nil
    }

    func closeOnboarding() {
        cancelManualConnection()
        cancelRefresh()
        onboarding = false
    }

    func openOnboarding() {
        if #available(macOS 13.0, *) {
            setupState.launchAtLogin = Self.isLaunchAtLoginEnabled()
        }
        lastError = nil
        onboarding = true
        Task { await refresh() }
    }

    private static func isLaunchAtLoginEnabled() -> Bool {
        if #available(macOS 13.0, *) {
            return SMAppService.mainApp.status == .enabled
        }
        return false
    }

    func connectManual() {
        cancelManualConnection()
        guard let url = manualURL() else { return }
        setupState.manualError = nil
        let task = Task { [weak self] in
            guard let self, await client.checkReachability(url) else {
                guard !Task.isCancelled, let self else { return }
                setupState.manualError = "Netdata could not be reached at this address."
                return
            }
            guard !Task.isCancelled else { return }
            startMonitoring(DiscoveryCandidate(baseURL: url, isParent: true, isLocal: false))
        }
        manualConnectTask = task
    }

    private func manualURL() -> URL? {
        let input = setupState.manualURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasScheme = input.range(of: "://") != nil
        let normalized: String
        if hasScheme {
            normalized = input
        } else {
            let components = URLComponents(string: "https://\(input)")
            let local = components?.host == "localhost" || components?.host == "127.0.0.1"
            let insecurePort = components?.port == 19999
            normalized = (local || insecurePort ? "http://" : "https://") + input
        }
        guard let components = URLComponents(string: normalized),
              components.scheme == "http" || components.scheme == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              let url = components.url
        else {
            setupState.manualError =
                "Enter an HTTP or HTTPS Netdata URL without credentials or query parameters."
            return nil
        }
        return url
    }

    func setHostIncluded(_ host: String, _ included: Bool) {
        if included {
            hiddenHostIDs.remove(host)
        } else {
            hiddenHostIDs.insert(host)
        }
        preferences.hiddenHostIDs = hiddenHostIDs
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        guard #available(macOS 13.0, *) else { return }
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
            setupState.launchAtLogin = SMAppService.mainApp.status == .enabled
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
