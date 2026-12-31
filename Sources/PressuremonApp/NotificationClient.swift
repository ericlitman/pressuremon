import Foundation
import PressuremonKit
import UserNotifications

@MainActor
protocol NotificationClient: AnyObject {
    var onMuteAction: (@MainActor (NotificationKey, String) -> Void)? { get set }
    var onOpenHost: (@MainActor (String) -> Void)? { get set }
    func authorizationStatus() async -> UNAuthorizationStatus
    func requestAuthorization() async -> Bool
    func deliver(_ events: [NotificationEvent]) async -> Set<NotificationKey>
    func removeDelivered(identifiers: [String])
    func removeAllDelivered()
}

final class NoopNotificationClient: NotificationClient {
    var onMuteAction: (@MainActor (NotificationKey, String) -> Void)?
    var onOpenHost: (@MainActor (String) -> Void)?

    func authorizationStatus() async -> UNAuthorizationStatus {
        .notDetermined
    }

    func requestAuthorization() async -> Bool {
        false
    }

    func deliver(_: [NotificationEvent]) async -> Set<NotificationKey> {
        []
    }

    func removeDelivered(identifiers _: [String]) {}
    func removeAllDelivered() {}
}

final class UserNotificationClient: NSObject, NotificationClient, UNUserNotificationCenterDelegate {
    private static let muteActionIdentifier = "pmon.mute"

    static var isBundledApp: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    var onMuteAction: (@MainActor (NotificationKey, String) -> Void)?
    var onOpenHost: (@MainActor (String) -> Void)?
    private let center = UNUserNotificationCenter.current()
    private var activeCategories: [String: UNNotificationCategory] = [:]

    override init() {
        super.init()
        center.delegate = self
        Task { await restoreCategories() }
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        await center.notificationSettings().authorizationStatus
    }

    func requestAuthorization() async -> Bool {
        await (try? center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func deliver(_ events: [NotificationEvent]) async -> Set<NotificationKey> {
        var delivered: Set<NotificationKey> = []
        for event in events {
            let identifier = event.key.notificationIdentifier
            activeCategories[identifier] = UNNotificationCategory(
                identifier: identifier,
                actions: [UNNotificationAction(
                    identifier: Self.muteActionIdentifier, title: event.muteActionTitle, options: []
                )],
                intentIdentifiers: []
            )
            registerCategories()
            let content = UNMutableNotificationContent()
            content.title = event.title
            content.body = event.body
            content.sound = .default
            content.categoryIdentifier = identifier
            content.userInfo = [
                "hostID": event.key.hostID,
                "hostName": event.hostName,
                "metric": event.key.metric.rawValue,
            ]
            do {
                try await center.add(
                    UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
                )
                delivered.insert(event.key)
            } catch {
                activeCategories[identifier] = nil
                registerCategories()
            }
        }
        return delivered
    }

    func removeDelivered(identifiers: [String]) {
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
        for identifier in identifiers {
            activeCategories[identifier] = nil
        }
        registerCategories()
    }

    func removeAllDelivered() {
        center.removeAllDeliveredNotifications()
        activeCategories = [:]
        registerCategories()
    }

    nonisolated func userNotificationCenter(
        _: UNUserNotificationCenter, willPresent _: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let action = response.actionIdentifier
        let userInfo = response.notification.request.content.userInfo
        guard let hostID = userInfo["hostID"] as? String,
              let hostName = userInfo["hostName"] as? String,
              let metricRaw = userInfo["metric"] as? String,
              let metric = NotificationMetric(rawValue: metricRaw)
        else { return }
        let key = NotificationKey(hostID: hostID, metric: metric)
        await handle(action: action, key: key, hostName: hostName)
    }

    private func handle(action: String, key: NotificationKey, hostName: String) {
        switch action {
        case Self.muteActionIdentifier: onMuteAction?(key, hostName)
        case UNNotificationDefaultActionIdentifier: onOpenHost?(key.hostID)
        default: break
        }
    }

    private func restoreCategories() async {
        let registered = await center.notificationCategories()
        for category in registered where activeCategories[category.identifier] == nil {
            activeCategories[category.identifier] = category
        }
    }

    private func registerCategories() {
        center.setNotificationCategories(Set(activeCategories.values))
    }
}
