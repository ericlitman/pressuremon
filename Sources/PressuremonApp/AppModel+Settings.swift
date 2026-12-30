import PressuremonKit

extension AppModel {
    var monitoredServer: DiscoveryCandidate? {
        preferences.selectedParentURL.map { url in
            setupState.candidates.first { $0.baseURL == url }
                ?? DiscoveryCandidate(baseURL: url, isLocal: url == DiscoveryService.localURL)
        }
    }

    var monitoredHosts: [DiscoveredHost] {
        guard snapshot.hosts.isEmpty else {
            return snapshot.hosts.map {
                DiscoveredHost(
                    id: $0.id, nodeName: $0.nodeName, status: $0.status,
                    operatingSystem: $0.operatingSystem, hardware: $0.hardware
                )
            }
        }
        return monitoredServer?.discoveredHosts ?? []
    }

    func openSettings() {
        setupState.launchAtLogin = Self.isLaunchAtLoginEnabled()
        showingSettings = true
        discoverServers()
        t3Sessions.discoverLocal()
    }

    func closeSettings() {
        settingsDiscoveryTask?.cancel()
        clearManualProbe()
        showingSettings = false
    }

    private func discoverServers() {
        settingsDiscoveryTask?.cancel()
        settingsDiscoveryTask = Task {
            let known = Set(
                [DiscoveryService.localURL, preferences.selectedParentURL].compactMap(\.self)
            )
            async let direct = discovery.probe(known)
            async let tailscale = discovery.probeTailscale()
            let found = await direct
            let others = await tailscale.candidates.filter { !known.contains($0.baseURL) }
            guard !Task.isCancelled, let ranked = try? discovery.rank(found + others) else {
                return
            }
            setupState.candidates = ranked
        }
    }
}
