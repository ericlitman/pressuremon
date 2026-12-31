import Foundation
import PressuremonKit

struct PeerCache {
    let peers: [TailscalePeer]
    let fetchedAt: ContinuousClock.Instant

    var isExpired: Bool {
        fetchedAt.duration(to: .now) > .seconds(60)
    }
}

extension AppModel {
    func handleBackgroundTimerTick() {
        guard !onboarding, !showingSettings, preferences.selectedParentURL != nil else {
            stalledRefreshGeneration = nil
            return
        }
        if isPopoverOpen {
            guard isRefreshing else {
                stalledRefreshGeneration = nil
                return
            }
            if stalledRefreshGeneration == refreshGeneration {
                stalledRefreshGeneration = nil
                cancelRefresh()
                startPolling(after: startRefresh())
            } else {
                stalledRefreshGeneration = refreshGeneration
            }
            return
        }
        stalledRefreshGeneration = nil
        cancelRefresh()
        startRefresh()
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

    func collapseExpandedIfHidden() {
        guard let expandedID else { return }
        let isVisible = snapshot.hosts.contains {
            $0.id == expandedID && !isHidden(id: $0.id, nodeName: $0.nodeName)
        }
        if !isVisible {
            self.expandedID = nil
            cancelDrilldown(expandedID)
        }
    }

    func invalidatePeerCache() {
        peerCache = nil
        peerCacheGeneration += 1
    }

    func startPolling(after refresh: Task<Void, Never>) {
        stopPolling()
        guard isPopoverOpen, !onboarding, !showingSettings,
              preferences.selectedParentURL != nil else { return }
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
        let cacheGeneration = peerCacheGeneration
        let peers = await tailscalePeers()
        if !Task.isCancelled, peerCacheGeneration == cacheGeneration {
            peerCache = PeerCache(peers: peers, fetchedAt: .now)
        }
        return peers
    }

    func refreshExpandedDrawer(with snapshot: FleetSnapshot) {
        guard let expandedID else { return }
        if let host = snapshot.hosts.first(where: { $0.id == expandedID }),
           !isHidden(id: host.id, nodeName: host.nodeName)
        {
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
