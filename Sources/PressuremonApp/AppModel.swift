import Foundation
import PressuremonKit
import ServiceManagement
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    @Published var snapshot = FleetSnapshot()
    @Published var expandedID: String?
    @Published var loadingIDs: Set<String> = []
    @Published var isRefreshing = false
    @Published var onboarding = !PreferencesStore().onboardingComplete
    @Published var setupState = OnboardingState()
    private let preferences = PreferencesStore()
    private let client = NetdataClient()
    private let discovery = DiscoveryService()
    private var timer: Timer?

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        if onboarding {
            setupState.phase = .discovering
            let candidates = await discovery.discover()
            setupState.candidates = candidates
            setupState.includedHostIDs = Set(candidates.flatMap(\.hosts))
            setupState.phase = candidates.isEmpty ? .manual : .ready
            return
        }
        guard let parent = preferences.selectedParentURL else { return }
        snapshot = await (try? client.fetchFleet(parent: parent, priorHistory: snapshot.history)) ??
            snapshot
    }

    func startMonitoring(_ candidate: DiscoveryCandidate) {
        preferences.selectedParentURL = candidate.baseURL
        preferences.onboardingComplete = true
        onboarding = false
        Task { await refresh() }
    }

    func setTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
    }

    func expand(_ host: HostTelemetry) {
        withAnimation(.easeInOut(duration: 0.2)) {
            expandedID = expandedID == host.id ? nil : host.id
        }
        guard expandedID == host.id, let parent = preferences.selectedParentURL else { return }
        loadingIDs.insert(host.id)
        Task {
            let updated = try? await client.fetchDrilldown(parent: parent, host: host)
            await MainActor.run {
                if let updated, let index = snapshot.hosts.firstIndex(where: { $0.id == host.id }) {
                    snapshot.hosts[index] = updated
                }
                loadingIDs.remove(host.id)
            }
        }
    }

    func connectManual() {
        guard let url = URL(string: setupState.manualURL
            .trimmingCharacters(in: .whitespacesAndNewlines))
        else {
            setupState.manualError = "Enter a valid Netdata URL."
            return
        }
        setupState.manualError = nil
        Task {
            if await client.checkReachability(url) {
                startMonitoring(DiscoveryCandidate(baseURL: url, isParent: true, isLocal: false))
            } else {
                setupState.manualError = "Netdata could not be reached at this address."
            }
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        setupState.launchAtLogin = enabled
        if #available(macOS 13.0, *) {
            let service = SMAppService.mainApp
            try? (enabled ? service.register() : service.unregister())
        }
    }
}
