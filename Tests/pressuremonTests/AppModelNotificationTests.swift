import Foundation
@testable import PressuremonApp
import PressuremonKit
import Testing
import UserNotifications

@MainActor
final class AppModelNotificationTests {
    private let suiteName = "AppModelNotificationTests-\(UUID().uuidString)"
    private let defaults: UserDefaults
    private let preferences: PreferencesStore
    private let client = TestNotificationClient()
    private let server: DiscoveryCandidate

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suiteName))
        preferences = PreferencesStore(defaults: defaults)
        let url = try #require(URL(string: "http://fleet.invalid:19999"))
        server = DiscoveryCandidate(baseURL: url)
    }

    deinit {
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
    }

    private func makeModel(configured: Bool = true) -> AppModel {
        if configured {
            preferences.selectedParentURL = server.baseURL
            preferences.onboardingComplete = true
        }
        return AppModel(
            preferences: preferences,
            fetchFleet: { _, _, _ in FleetSnapshot() },
            tailscalePeers: { [] },
            runDiscovery: { _ in },
            notificationClient: client,
            loginService: TestLoginService()
        )
    }

    @Test(arguments: [nil, true, false] as [Bool?])
    func preferencePreservesStoredChoice(_ stored: Bool?) async {
        if let stored {
            preferences.notificationsEnabled = stored
        }
        let model = makeModel()
        model.handlePopoverOpened()
        await model.notificationEnableTask?.value
        model.handlePopoverClosed()

        #expect(model.notificationsEnabled == (stored ?? true))
        #expect(defaults.object(forKey: "notificationsEnabled") as? Bool == stored)
        #expect(client.requests == (stored == false ? 0 : 1))
    }

    @Test func onboardingRequestsOnlyAfterSelection() async {
        let model = makeModel(configured: false)
        model.handlePopoverOpened()
        await model.notificationEnableTask?.value
        #expect(client.requests == 0)

        model.startMonitoring(server)
        #expect(!model.onboarding)
        #expect(preferences.selectedParentURL == server.baseURL)
        await model.notificationEnableTask?.value
        #expect(client.requests == 1)
        #expect(model.isNotificationMonitoringActive)
        model.handlePopoverClosed()
    }

    @Test(arguments: [false, true])
    func settingsRequestsAfterFirstSelection(manual: Bool) async {
        let model = makeModel(configured: false)
        model.openSettings()
        model.handlePopoverOpened()
        await model.notificationEnableTask?.value
        #expect(!model.onboarding)
        #expect(!preferences.onboardingComplete)
        #expect(client.requests == 0)

        if manual {
            model.setupState.phase = .manual
            model.setupState.manualProbedCandidate = server
            model.connectManualCandidate()
            #expect(model.setupState.phase == .ready)
        } else {
            model.selectSettingsServer(server)
        }
        #expect(preferences.onboardingComplete)
        #expect(model.setupState.selectedCandidateID == server.id)
        await model.notificationEnableTask?.value
        #expect(client.requests == 1)
        model.handlePopoverClosed()
    }

    @Test func upgradeRequestsOnDashboardOpenAndRespectsDenial() async {
        client.onRequest = { .denied }
        let model = makeModel()
        await model.refresh()
        await model.notificationEnableTask?.value
        #expect(client.requests == 0)

        model.handlePopoverOpened()
        await model.notificationEnableTask?.value
        #expect(model.notificationAuthorization == .denied)
        #expect(!model.isNotificationMonitoringActive)
        model.handlePopoverClosed()
        model.handlePopoverOpened()
        await model.notificationEnableTask?.value
        #expect(client.requests == 1)
        model.handlePopoverClosed()
    }

    @Test func overlappingTriggersAndLateGrantRespectSwitchOff() async throws {
        let prompt = PendingRequests<UNAuthorizationStatus>()
        client.onRequest = { await (try? prompt.request()) ?? .denied }
        preferences.notificationsEnabled = false
        let model = makeModel()
        model.openSettings()
        model.handlePopoverOpened()
        model.setNotificationsEnabled(true)
        #expect(preferences.notificationsEnabled)
        let response = try await prompt.next()
        model.handlePopoverClosed()
        model.handlePopoverOpened()
        await model.refreshTask?.value
        #expect(model.lastUpdated != nil)
        #expect(!model.isNotificationMonitoringActive)
        model.setNotificationsEnabled(false)
        model.handlePopoverClosed()
        response.resume(returning: .authorized)
        await model.notificationEnableTask?.value

        #expect(client.requests == 1)
        #expect(model.notificationAuthorization == .authorized)
        #expect(!model.isPopoverOpen)
        #expect(!model.notificationsEnabled)
        #expect(!preferences.notificationsEnabled)
        #expect(!model.isNotificationMonitoringActive)
        model.setNotificationsEnabled(true)
        #expect(model.timer?.timeInterval == 60)
        await model.notificationEnableTask?.value
        #expect(client.requests == 1)
    }

    @Test func switchOffDuringStatusReadSkipsRequest() async throws {
        let read = PendingRequests<Void>()
        client.onRead = { try? await read.request() }
        let model = makeModel()
        model.handlePopoverOpened()
        let response = try await read.next()
        model.setNotificationsEnabled(false)
        response.resume(returning: ())
        await model.notificationEnableTask?.value
        #expect(client.requests == 0)
        model.handlePopoverClosed()
    }

    @Test func firstUndecidedReadingClearsPendingAlertBeforeGrant() async {
        let key = NotificationKey(hostID: "studio", metric: .status)
        preferences.redNotificationState = [key: .pending(since: .distantPast)]
        let model = makeModel()
        model.handlePopoverOpened()
        await model.refreshTask?.value
        await model.notificationEnableTask?.value
        #expect(model.isNotificationMonitoringActive)
        #expect(preferences.redNotificationState == nil)
        await model.evaluateNotifications(for: FleetSnapshot(
            hosts: [HostTelemetry(id: key.hostID, status: .offline)]
        ))
        #expect(client.events.isEmpty)
        #expect(preferences.redNotificationState?[key] == .suppressed(delivered: false))
        model.handlePopoverClosed()
    }
}

final class TestNotificationClient: NotificationClient {
    var onMuteAction: (@MainActor (NotificationKey, String) -> Void)?
    var onOpenHost: (@MainActor (String) -> Void)?
    var onRead: (() async -> Void)?
    var onRequest: () async -> UNAuthorizationStatus = { .authorized }
    var status: UNAuthorizationStatus = .notDetermined
    var requests = 0
    var events: [NotificationEvent] = []

    func authorizationStatus() async -> UNAuthorizationStatus {
        await onRead?()
        return status
    }

    func requestAuthorization() async -> Bool {
        requests += 1
        status = await onRequest()
        return status == .authorized
    }

    func deliver(_ events: [NotificationEvent]) async -> Set<NotificationKey> {
        self.events += events
        return Set(events.map(\.key))
    }

    func removeDelivered(identifiers _: [String]) {}
    func removeAllDelivered() {}
}
