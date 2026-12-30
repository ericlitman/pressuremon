import Foundation
import PressuremonKit

extension AppModel {
    var selectedCandidate: DiscoveryCandidate? {
        setupState.candidates.first { $0.id == setupState.selectedCandidateID }
    }

    func performDiscovery(generation: Int) async {
        if setupState.candidates.isEmpty {
            setupState.phase = .discovering
        }
        setupState.localProbe = .probing
        setupState.tailscaleProbe = .probing
        setupState.discoveryFinished = false
        discoveredCandidateIDs = []
        async let saved: Void = probeSaved(generation: generation)
        async let local: Void = probeLocal(generation: generation)
        async let tailscale: Void = probeTailscale(generation: generation)
        _ = await (saved, local, tailscale)
        guard isCurrent(generation) else { return }
        pruneCandidates()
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
        tailscaleProbeHosts = []
        let result = await discovery.probeTailscale { @MainActor [weak self] candidate in
            guard let self, isCurrent(generation) else { return }
            tailscaleProbeHosts.insert(candidate.baseURL.host ?? candidate.id)
            setupState.tailscaleProbe = .found(tailscaleProbeHosts.count)
            mergeDiscovered([candidate])
        }
        guard isCurrent(generation) else { return }
        setupState.tailscaleProbe = if !result.isAvailable {
            .unavailable
        } else if tailscaleProbeHosts.isEmpty {
            .none
        } else {
            .found(tailscaleProbeHosts.count)
        }
    }

    private func mergeDiscovered(_ incoming: [DiscoveryCandidate]) {
        guard !incoming.isEmpty else { return }
        discoveredCandidateIDs.formUnion(incoming.map(\.id))
        let existing = setupState.candidates.filter { candidate in
            !incoming.contains { $0.id == candidate.id }
        }
        rankCandidates(incoming + existing)
    }

    private func pruneCandidates() {
        let retainedIDs = discoveredCandidateIDs.union(manualCandidateIDs)
        guard !retainedIDs.isEmpty || !preferences.onboardingComplete else { return }
        rankCandidates(setupState.candidates.filter { retainedIDs.contains($0.id) })
    }

    private func rankCandidates(_ candidates: [DiscoveryCandidate]) {
        do {
            setupState.candidates = try discovery.rank(candidates)
        } catch {
            lastError = error.localizedDescription
            return
        }
        if selectedCandidate == nil {
            userSelectedCandidate = false
        }
        if !userSelectedCandidate {
            let saved = setupState.candidates.first { $0.baseURL == preferences.selectedParentURL }
            setupState.selectedCandidateID = (saved ?? setupState.candidates.first)?.id
        }
        if setupState.phase != .manual {
            setupState.phase = setupState.candidates.isEmpty ? .discovering : .ready
        }
    }

    func cancelManualProbeTask() {
        manualProbeTask?.cancel()
        manualProbeTask = nil
        setupState.isProbingManual = false
    }

    func clearManualProbe() {
        cancelManualProbeTask()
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
        manualCandidateIDs.insert(candidate.id)
        selectCandidate(candidate.id)
        setupState.manualURL = ""
        backFromManual()
    }

    func backFromManual() {
        clearManualProbe()
        setupState.phase = setupState.candidates.isEmpty ? .discovering : .ready
        if setupState.phase == .discovering, !setupState.discoveryFinished, !isRefreshing {
            startRefresh()
        }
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
        userSelectedCandidate = true
        for host in hosts {
            hiddenHostIDs.remove(host.nodeName)
            if included {
                hiddenHostIDs.remove(host.id)
            } else {
                hiddenHostIDs.insert(host.id)
            }
        }
        preferences.hiddenHostIDs = hiddenHostIDs
        if !included {
            collapseExpandedIfHidden()
        }
    }
}
