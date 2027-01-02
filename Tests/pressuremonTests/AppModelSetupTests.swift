import Foundation
@testable import PressuremonApp
import PressuremonKit
import ServiceManagement
import Testing

@MainActor
final class AppModelSetupTests {
    private let suiteName = "AppModelSetupTests-\(UUID().uuidString)"
    private let preferences: PreferencesStore
    private let login = TestLoginService()
    private let notifications = TestNotificationClient()
    private let server: DiscoveryCandidate

    init() throws {
        preferences = try PreferencesStore(defaults: #require(UserDefaults(suiteName: suiteName)))
        let url = try #require(URL(string: "http://fleet.invalid:19999"))
        server = DiscoveryCandidate(baseURL: url)
    }

    deinit {
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
    }

    private func makeModel() -> AppModel {
        AppModel(
            preferences: preferences,
            fetchFleet: { _, _, _ in FleetSnapshot() },
            tailscalePeers: { [] },
            runDiscovery: { _ in },
            notificationClient: notifications,
            loginService: login
        )
    }

    @Test func freshSetupDefaultsToOnWithoutRegistering() {
        let model = makeModel()
        #expect(model.setupState.launchAtLogin)
        #expect(login.changes.isEmpty)
    }

    @Test(arguments: [false, true], [false, true])
    func firstSelectionAppliesChoiceOnce(inSettings: Bool, enabled: Bool) {
        let model = makeModel()
        if inSettings {
            model.openSettings()
        }
        if !enabled {
            model.setLaunchAtLogin(false)
        }
        #expect(login.changes.isEmpty)
        if inSettings {
            model.selectSettingsServer(server)
        } else {
            model.startMonitoring(server)
        }
        #expect(preferences.onboardingComplete)
        #expect(model.setupState.launchAtLogin == enabled)
        #expect(login.changes == (enabled ? [true] : []))
    }

    @Test(arguments: [false, true])
    func settingsRoundTripPreservesChoice(enabled: Bool) {
        login.status = enabled ? .notRegistered : .enabled
        let model = makeModel()
        model.setLaunchAtLogin(enabled)
        model.openSettings()
        #expect(model.setupState.launchAtLogin == enabled)
        model.closeSettings()
        #expect(model.onboarding)
        #expect(model.setupState.launchAtLogin == enabled)
        #expect(login.changes.isEmpty)
    }

    @Test(arguments: [false, true], [false, true])
    func restartDuringSetupPreservesChoice(inSettings: Bool, enabled: Bool) {
        let interrupted = makeModel()
        interrupted.setLaunchAtLogin(!enabled)
        if inSettings {
            interrupted.openSettings()
        }
        interrupted.setLaunchAtLogin(enabled)
        let model = makeModel()
        #expect(model.setupState.launchAtLogin == enabled)
        model.startMonitoring(server)
        #expect(login.changes == (enabled ? [true] : []))
    }

    @Test(arguments: [false, true])
    func firstSelectionRespectsExistingRegistration(enabled: Bool) {
        login.status = .enabled
        let model = makeModel()
        model.setLaunchAtLogin(enabled)
        #expect(login.changes.isEmpty)
        model.startMonitoring(server)
        #expect(login.changes == (enabled ? [] : [false]))
        #expect(model.setupState.launchAtLogin == enabled)
    }

    @Test(arguments: [false, true])
    func completedSetupKeepsLoginStateAcrossServerChanges(enabled: Bool) {
        preferences.onboardingComplete = true
        preferences.selectedParentURL = URL(string: "http://previous.invalid:19999")
        login.status = enabled ? .enabled : .notRegistered
        let model = makeModel()
        #expect(model.setupState.launchAtLogin == enabled)
        model.openSettings()
        model.selectSettingsServer(server)
        #expect(model.setupState.launchAtLogin == enabled)
        #expect(login.changes.isEmpty)
        model.setLaunchAtLogin(!enabled)
        #expect(login.changes == [!enabled])
        #expect(model.setupState.launchAtLogin != enabled)
    }

    @Test func failedRegistrationStillStartsMonitoring() async {
        login.failRegistration = true
        let model = makeModel()
        model.handlePopoverOpened()
        model.startMonitoring(server)
        defer { model.handlePopoverClosed() }
        #expect(login.changes == [true])
        #expect(preferences.selectedParentURL == server.baseURL)
        #expect(preferences.onboardingComplete)
        #expect(!model.onboarding)
        #expect(!model.setupState.launchAtLogin)
        #expect(model.pollingTask != nil)
        await model.notificationEnableTask?.value
        #expect(notifications.requests == 1)
    }
}

final class TestLoginService: LoginService {
    var status: SMAppService.Status = .notRegistered
    var changes: [Bool] = []
    var failRegistration = false

    func register() throws {
        changes.append(true)
        if failRegistration {
            throw CocoaError(.fileWriteNoPermission)
        }
        status = .enabled
    }

    func unregister() {
        changes.append(false)
        status = .notRegistered
    }
}
