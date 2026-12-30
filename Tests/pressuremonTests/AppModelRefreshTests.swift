import Combine
import Foundation
@testable import PressuremonApp
import PressuremonKit
import Testing

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
final class AppModelRefreshTests {
    private let suiteName = "AppModelRefreshTests-\(UUID().uuidString)"
    private let preferences: PreferencesStore
    private let fleet = PendingRequests<FleetSnapshot>()
    private let drilldowns = PendingRequests<HostDrilldown>()
    private let peers = PeerSource()

    init() throws {
        preferences = try PreferencesStore(defaults: #require(UserDefaults(suiteName: suiteName)))
        preferences.selectedParentURL = URL(string: "http://fleet.invalid:19999")
        preferences.onboardingComplete = true
    }

    deinit {
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
    }

    private func makeModel(pollInterval: Duration = .milliseconds(5)) -> AppModel {
        let model = AppModel(
            preferences: preferences,
            fetchFleet: { [fleet] _, _, _ in try await fleet.request() },
            fetchDrilldown: { [drilldowns] _, _ in try await drilldowns.request() },
            tailscalePeers: { [peers] in await peers.fetch() },
            pollInterval: pollInterval
        )
        model.snapshot = snapshot(at: 0)
        model.lastUpdated = model.snapshot.collectedAt
        return model
    }

    private func snapshot(at seconds: TimeInterval) -> FleetSnapshot {
        FleetSnapshot(
            hosts: [HostTelemetry(id: "studio"), HostTelemetry(id: "mini")],
            collectedAt: Date(timeIntervalSince1970: seconds)
        )
    }

    private func drilldown(_ process: String) -> HostDrilldown {
        HostDrilldown(processes: [HostProcess(name: process)])
    }

    private func eventually(_ condition: () -> Bool) async throws {
        while !condition() {
            try Task.checkCancellation()
            await Task.yield()
        }
    }

    private func expectNoFurtherFetches(
        for duration: Duration = .milliseconds(100)
    ) async throws {
        let count = fleet.startCount
        try await Task.sleep(for: duration)
        #expect(fleet.startCount == count)
    }

    @Test func openingRefreshesImmediatelyAndKeepsSnapshotAndDrawer() async throws {
        let model = makeModel(pollInterval: .seconds(60))
        model.expandedID = "studio"

        model.handlePopoverOpened()
        #expect(model.isRefreshing)
        let request = try await fleet.next()
        #expect(fleet.startCount == 1)
        #expect(model.snapshot == snapshot(at: 0))
        #expect(model.expandedID == "studio")

        request.resume(returning: snapshot(at: 1))
        try await eventually { !model.isRefreshing }
        #expect(model.snapshot == snapshot(at: 1))
        #expect(model.expandedID == "studio")

        model.handlePopoverClosed()
        try await drilldowns.next().resume(returning: drilldown("done"))
    }

    @Test func visiblePollingRepeatsWithoutOverlapping() async throws {
        let model = makeModel()
        model.handlePopoverOpened()
        for tick in 1 ... 4 {
            let request = try await fleet.next()
            try await expectNoFurtherFetches()
            #expect(fleet.startCount == tick)
            request.resume(returning: snapshot(at: TimeInterval(tick)))
        }
        let last = try await fleet.next()
        #expect(model.lastUpdated == Date(timeIntervalSince1970: 4))
        #expect(fleet.maxInFlight == 1)

        model.handlePopoverClosed()
        last.resume(returning: snapshot(at: 5))
    }

    @Test func failedTickKeepsLastUpdatedAndClearsRefreshing() async throws {
        let model = makeModel()
        var refreshing: [Bool] = []
        let observation = model.$isRefreshing.sink { refreshing.append($0) }
        defer { observation.cancel() }

        model.handlePopoverOpened()
        try await fleet.next().resume(returning: snapshot(at: 1))
        let failing = try await fleet.next()
        #expect(model.lastUpdated == Date(timeIntervalSince1970: 1))

        failing.resume(throwing: URLError(.timedOut))
        let recovering = try await fleet.next()
        #expect(refreshing == [false, true, false, true, false, true])
        #expect(model.lastUpdated == Date(timeIntervalSince1970: 1))
        #expect(model.snapshot == snapshot(at: 1))
        #expect(model.lastError != nil)

        recovering.resume(returning: snapshot(at: 3))
        let last = try await fleet.next()
        #expect(model.lastUpdated == Date(timeIntervalSince1970: 3))
        #expect(model.lastError == nil)

        model.handlePopoverClosed()
        last.resume(returning: snapshot(at: 4))
    }

    @Test(arguments: [true, false])
    func closingStopsPolling(whileFetching: Bool) async throws {
        let model = makeModel(pollInterval: .milliseconds(whileFetching ? 5 : 100))
        model.handlePopoverOpened()
        let request = try await fleet.next()
        if whileFetching {
            model.handlePopoverClosed()
            request.resume(returning: snapshot(at: 1))
            try await eventually { !model.isRefreshing }
        } else {
            request.resume(returning: snapshot(at: 1))
            try await eventually { !model.isRefreshing }
            model.handlePopoverClosed()
        }
        try await expectNoFurtherFetches(for: .milliseconds(250))
        #expect(fleet.startCount == 1)
        #expect(model.lastUpdated == Date(timeIntervalSince1970: 1))
    }

    @Test func rapidReopenLeavesOneLoop() async throws {
        let model = makeModel()
        model.handlePopoverOpened()
        let first = try await fleet.next()
        model.handlePopoverClosed()
        model.handlePopoverOpened()
        try await expectNoFurtherFetches()
        #expect(fleet.startCount == 1)

        first.resume(returning: snapshot(at: 1))
        try await fleet.next().resume(returning: snapshot(at: 2))
        let third = try await fleet.next()
        #expect(fleet.maxInFlight == 1)

        model.handlePopoverClosed()
        third.resume(returning: snapshot(at: 3))
        try await eventually { !model.isRefreshing }
        try await expectNoFurtherFetches()
    }

    @Test func settingsPausesPollingUntilTheDashboardReturns() async throws {
        let model = makeModel(pollInterval: .milliseconds(100))
        model.handlePopoverOpened()
        try await fleet.next().resume(returning: snapshot(at: 1))
        try await eventually { !model.isRefreshing }

        model.openOnboarding()
        try await expectNoFurtherFetches(for: .milliseconds(250))
        #expect(fleet.startCount == 1)

        model.closeOnboarding()
        let resumed = try await fleet.next()
        try await expectNoFurtherFetches()
        #expect(fleet.startCount == 2)
        resumed.resume(returning: snapshot(at: 2))
        let polled = try await fleet.next()

        model.openOnboarding()
        model.handlePopoverClosed()
        polled.resume(returning: snapshot(at: 3))
        try await expectNoFurtherFetches(for: .milliseconds(250))
        #expect(!model.onboarding)
        #expect(model.lastUpdated == Date(timeIntervalSince1970: 2))
    }

    @Test func settingsRunsDiscoveryOnceInsteadOfPolling() async throws {
        let model = makeModel(pollInterval: .milliseconds(50))
        model.handlePopoverOpened()
        try await fleet.next().resume(returning: snapshot(at: 1))
        try await eventually { !model.isRefreshing }

        model.openOnboarding()
        try await eventually { !model.isRefreshing }
        var refreshing: [Bool] = []
        let observation = model.$isRefreshing.sink { refreshing.append($0) }
        defer { observation.cancel() }
        try await expectNoFurtherFetches(for: .milliseconds(250))
        #expect(refreshing == [false])

        model.handlePopoverClosed()
    }

    @Test func switchingServersReplacesTheActiveRefreshOnce() async throws {
        let model = makeModel()
        model.handlePopoverOpened()
        let stale = try await fleet.next()

        try model.startMonitoring(DiscoveryCandidate(
            baseURL: #require(URL(string: "http://other.invalid:19999"))
        ))
        let replacement = try await fleet.next()
        stale.resume(returning: snapshot(at: 1))
        try await expectNoFurtherFetches()
        #expect(fleet.startCount == 2)
        #expect(model.snapshot.hosts.isEmpty)
        #expect(model.isRefreshing)

        replacement.resume(returning: snapshot(at: 2))
        let polled = try await fleet.next()
        #expect(model.lastUpdated == Date(timeIntervalSince1970: 2))

        model.handlePopoverClosed()
        polled.resume(returning: snapshot(at: 3))
    }

    @Test func manualRefreshJoinsTheActiveFetch() async throws {
        let model = makeModel(pollInterval: .seconds(60))
        model.handlePopoverOpened()
        let request = try await fleet.next()

        let manual = Task { await model.refresh() }
        await Task.yield()
        request.resume(returning: snapshot(at: 1))
        await manual.value
        #expect(fleet.startCount == 1)
        #expect(model.lastUpdated == Date(timeIntervalSince1970: 1))
        #expect(!model.isRefreshing)

        model.handlePopoverClosed()
    }

    @Test func manualRefreshRestartsThePollInterval() async throws {
        let interval = Duration.milliseconds(400)
        let model = makeModel(pollInterval: interval)
        model.handlePopoverOpened()
        try await fleet.next().resume(returning: snapshot(at: 1))
        try await Task.sleep(for: .milliseconds(200))

        let manual = Task { await model.refresh() }
        let request = try await fleet.next()
        let finished = ContinuousClock.now
        request.resume(returning: snapshot(at: 2))
        await manual.value

        let polled = try await fleet.next()
        #expect(finished.duration(to: .now) >= interval)
        #expect(fleet.startCount == 3)

        model.handlePopoverClosed()
        polled.resume(returning: snapshot(at: 3))
    }
}

extension AppModelRefreshTests {
    @Test func slowDrilldownSurvivesFleetTicksThenRefreshes() async throws {
        let model = makeModel()
        model.toggleExpanded("studio")
        let slow = try await drilldowns.next()

        model.handlePopoverOpened()
        for tick in 1 ... 3 {
            try await fleet.next().resume(returning: snapshot(at: TimeInterval(tick)))
        }
        let held = try await fleet.next()
        #expect(drilldowns.startCount == 1)
        #expect(model.expandedID == "studio")

        slow.resume(returning: drilldown("slow"))
        try await eventually { !model.loadingIDs.contains("studio") }
        #expect(model.drilldowns["studio"] == drilldown("slow"))

        held.resume(returning: snapshot(at: 4))
        try await drilldowns.next().resume(returning: drilldown("fresh"))
        try await eventually { model.drilldowns["studio"] == self.drilldown("fresh") }
        #expect(model.expandedID == "studio")
        #expect(drilldowns.maxInFlight == 1)

        model.toggleExpanded("studio")
        model.handlePopoverClosed()
        fleet.finishAll(returning: snapshot(at: 5))
        drilldowns.finishAll(returning: drilldown("late"))
    }

    @Test func expandingAnotherHostDiscardsThePreviousDrilldown() async throws {
        let model = makeModel()
        model.toggleExpanded("studio")
        let previous = try await drilldowns.next()
        model.toggleExpanded("mini")
        let current = try await drilldowns.next()

        previous.resume(returning: drilldown("previous"))
        current.resume(returning: drilldown("current"))
        try await eventually { model.loadingIDs.isEmpty }
        #expect(model.drilldowns == ["mini": drilldown("current")])
    }

    @Test func drilldownErrorStaysVisibleDuringRetry() async throws {
        let model = makeModel()
        model.toggleExpanded("studio")
        try await drilldowns.next().resume(throwing: URLError(.timedOut))
        try await eventually { model.drilldownErrors["studio"] != nil }

        model.handlePopoverOpened()
        try await fleet.next().resume(returning: snapshot(at: 1))
        let retry = try await drilldowns.next()
        #expect(model.drilldownErrors["studio"] != nil)

        retry.resume(returning: drilldown("recovered"))
        try await eventually { model.drilldownErrors["studio"] == nil }

        model.toggleExpanded("studio")
        model.handlePopoverClosed()
        fleet.finishAll(returning: snapshot(at: 2))
        drilldowns.finishAll(returning: drilldown("late"))
    }

    @Test func peersAreReusedAcrossTicksAndReloadedOnOpenAndManualRefresh() async throws {
        let model = makeModel()
        model.handlePopoverOpened()
        for tick in 1 ... 3 {
            try await fleet.next().resume(returning: snapshot(at: TimeInterval(tick)))
        }
        let held = try await fleet.next()
        #expect(peers.fetchCount == 1)
        model.handlePopoverClosed()
        held.resume(returning: snapshot(at: 4))
        try await eventually { !model.isRefreshing }

        model.handlePopoverOpened()
        try await fleet.next().resume(returning: snapshot(at: 5))
        try await eventually { !model.isRefreshing }
        #expect(peers.fetchCount == 2)
        model.handlePopoverClosed()

        let manual = Task { await model.refresh() }
        try await fleet.next().resume(returning: snapshot(at: 6))
        await manual.value
        #expect(peers.fetchCount == 3)
    }
}

@MainActor
private final class PeerSource {
    private(set) var fetchCount = 0

    func fetch() -> [TailscalePeer] {
        fetchCount += 1
        return []
    }
}

@MainActor
private final class PendingRequests<Output: Sendable> {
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
