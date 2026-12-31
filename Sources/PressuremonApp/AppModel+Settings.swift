import PressuremonKit

extension AppModel {
    var monitoredServer: DiscoveryCandidate? {
        preferences.selectedParentURL.map { url in
            setupState.candidates.first { $0.baseURL == url }
                ?? DiscoveryCandidate(baseURL: url, isLocal: url == DiscoveryService.localURL)
        }
    }

    var monitoredHosts: [DiscoveredHost] {
        guard let server = monitoredServer else { return [] }
        return server.discoveredHosts.isEmpty
            ? DiscoveryCandidate(baseURL: server.baseURL, snapshot: snapshot).discoveredHosts
            : server.discoveredHosts
    }

    func openSettings() {
        setupState.launchAtLogin = Self.isLaunchAtLoginEnabled()
        showingSettings = true
        stopPolling()
        discoverServers()
        t3Sessions.discoverLocal()
    }

    func closeSettings() {
        settingsDiscoveryTask?.cancel()
        clearManualProbe()
        showingSettings = false
        if isPopoverOpen, !onboarding, preferences.selectedParentURL != nil {
            startPolling(after: startRefresh())
        }
    }

    private func discoverServers() {
        settingsDiscoveryTask?.cancel()
        if let runDiscovery {
            let generation = refreshGeneration
            settingsDiscoveryTask = Task { await runDiscovery(generation) }
            return
        }
        settingsDiscoveryTask = Task {
            let known = Set(
                [DiscoveryService.localURL, preferences.selectedParentURL].compactMap(\.self)
            )
            async let direct = discovery.probe(known)
            async let tailscale = discovery.probeTailscale()
            let found = await direct
            let others = await tailscale.candidates.filter { !known.contains($0.baseURL) }
            let discovered = found + others
            let retained = setupState.candidates.filter { candidate in
                !discovered.contains { $0.id == candidate.id }
                    && (manualCandidateIDs.contains(candidate.id)
                        || candidate.baseURL == preferences.selectedParentURL)
            }
            guard !Task.isCancelled, let ranked = try? discovery.rank(discovered + retained) else {
                return
            }
            setupState.candidates = ranked
        }
    }
}
