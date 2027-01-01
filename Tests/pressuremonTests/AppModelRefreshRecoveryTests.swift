import Combine
import Foundation
@testable import PressuremonApp
import PressuremonKit
import Testing

@MainActor
@Suite(.serialized)
final class AppModelRefreshRecoveryTests {
    private let suiteName = "AppModelRefreshRecoveryTests-\(UUID().uuidString)"
    private let preferences: PreferencesStore
    private let fleet = PendingRequests<FleetSnapshot>()
    private let drilldowns = PendingRequests<HostDrilldown>()
    private let peers = PendingRequests<[TailscalePeer]>()
    private let immediatePeers = PeerSource()

    init() throws {
        preferences = try PreferencesStore(defaults: #require(UserDefaults(suiteName: suiteName)))
        preferences.selectedParentURL = URL(string: "http://fleet.invalid:19999")
        preferences.onboardingComplete = true
    }

    deinit {
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
    }

    private func makeModel(
        pollInterval: Duration = .milliseconds(5),
        immediatePeers: Bool = true
    ) -> AppModel {
        let peerFetch: AppModel.FetchPeers = if immediatePeers {
            { [immediatePeers = self.immediatePeers] in await immediatePeers.fetch() }
        } else {
            { [peers] in await (try? peers.request()) ?? [] }
        }
        let model = AppModel(
            preferences: preferences,
            fetchFleet: { [fleet] _, _, _ in try await fleet.request() },
            fetchDrilldown: { [drilldowns] _, _ in try await drilldowns.request() },
            tailscalePeers: peerFetch,
            runDiscovery: { _ in },
            pollInterval: pollInterval,
            loginService: TestLoginService()
        )
        model.snapshot = snapshot(at: 0)
        model.lastUpdated = model.snapshot.collectedAt
        return model
    }

    private func snapshot(at seconds: TimeInterval) -> FleetSnapshot {
        FleetSnapshot(
            hosts: [HostTelemetry(id: "studio", nodeName: "studio")],
            collectedAt: Date(timeIntervalSince1970: seconds)
        )
    }

    private func eventually(_ condition: () -> Bool) async throws {
        while !condition() {
            try Task.checkCancellation()
            await Task.yield()
        }
    }

    @Test func switchingServersInvalidatesCachedPeers() async throws {
        let model = makeModel(pollInterval: .seconds(60))
        model.handlePopoverOpened()
        try await fleet.next().resume(returning: snapshot(at: 1))
        try await eventually { !model.isRefreshing }
        #expect(immediatePeers.fetchCount == 1)

        try model.startMonitoring(DiscoveryCandidate(
            baseURL: #require(URL(string: "http://other.invalid:19999"))
        ))
        try await fleet.next().resume(returning: snapshot(at: 2))
        try await eventually { !model.isRefreshing }
        #expect(immediatePeers.fetchCount == 2)
        model.handlePopoverClosed()
    }

    @Test func dismissingFirstRunOnboardingWithoutServerDoesNotPoll() async throws {
        preferences.selectedParentURL = nil
        preferences.onboardingComplete = false
        let model = makeModel(pollInterval: .milliseconds(5))
        var refreshing: [Bool] = []
        let observation = model.$isRefreshing.sink { refreshing.append($0) }
        defer { observation.cancel() }

        model.handlePopoverOpened()
        try await eventually { !model.isRefreshing }
        refreshing = []
        model.closeOnboarding()
        try await Task.sleep(for: .milliseconds(100))
        #expect(fleet.startCount == 0)
        #expect(refreshing.allSatisfy { !$0 })
        model.handlePopoverClosed()
    }

    @Test func hidingExpandedHostInSettingsStopsDrawerRefreshes() async throws {
        let model = makeModel(pollInterval: .seconds(60))
        model.toggleExpanded("studio")
        try await drilldowns.next().resume(returning: HostDrilldown())
        try await eventually { model.loadingIDs.isEmpty }

        model.openSettings()
        model.setHostIncluded(DiscoveredHost(id: "studio", nodeName: "studio"), false)
        #expect(model.expandedID == nil)

        model.closeSettings()
        model.handlePopoverOpened()
        try await fleet.next().resume(returning: snapshot(at: 1))
        try await eventually { !model.isRefreshing }
        #expect(drilldowns.startCount == 1)
        model.handlePopoverClosed()
    }

    @Test func inFlightPeerLookupDoesNotUndoCacheReset() async throws {
        let model = makeModel(pollInterval: .milliseconds(5), immediatePeers: false)
        model.handlePopoverOpened()
        let firstPeers = try await peers.next()
        model.handlePopoverClosed()
        model.handlePopoverOpened()
        firstPeers.resume(returning: [])
        try await fleet.next().resume(returning: snapshot(at: 1))

        let secondPeers = try await peers.next()
        #expect(peers.startCount == 2)
        model.handlePopoverClosed()
        secondPeers.resume(returning: [])
        fleet.finishAll(returning: snapshot(at: 2))
    }

    @Test func backgroundTimerRecoversStalledRefreshWhenClosedAndOpen() async throws {
        let model = makeModel(pollInterval: .seconds(60))
        model.handleBackgroundTimerTick()
        let stuckClosed = try await fleet.next()
        model.handleBackgroundTimerTick()
        let recoveredClosed = try await fleet.next()
        #expect(fleet.startCount == 2)
        stuckClosed.resume(returning: snapshot(at: 1))
        recoveredClosed.resume(returning: snapshot(at: 2))
        try await eventually { !model.isRefreshing }
        #expect(model.lastUpdated == Date(timeIntervalSince1970: 2))

        model.handlePopoverOpened()
        let stuckOpen = try await fleet.next()
        model.handleBackgroundTimerTick()
        #expect(fleet.startCount == 3)
        model.handleBackgroundTimerTick()
        let recoveredOpen = try await fleet.next()
        #expect(fleet.startCount == 4)
        stuckOpen.resume(returning: snapshot(at: 3))
        recoveredOpen.resume(returning: snapshot(at: 4))
        try await eventually { !model.isRefreshing }
        #expect(model.lastUpdated == Date(timeIntervalSince1970: 4))
        model.handlePopoverClosed()
    }
}

@MainActor
final class PeerSource {
    private(set) var fetchCount = 0

    func fetch() -> [TailscalePeer] {
        fetchCount += 1
        return []
    }
}

@MainActor
final class PendingRequests<Output: Sendable> {
    private(set) var startCount = 0
    private(set) var maxInFlight = 0
    private var inFlight = 0
    private var pending: [CheckedContinuation<Output, any Error>] = []

    func request() async throws -> Output {
        startCount += 1
        inFlight += 1
        maxInFlight = max(maxInFlight, inFlight)
        defer { inFlight -= 1 }
        return try await withCheckedThrowingContinuation { pending.append($0) }
    }

    func next() async throws -> CheckedContinuation<Output, any Error> {
        while pending.isEmpty {
            try Task.checkCancellation()
            await Task.yield()
        }
        return pending.removeFirst()
    }

    func finishAll(returning output: Output) {
        for continuation in pending {
            continuation.resume(returning: output)
        }
        pending = []
    }
}
