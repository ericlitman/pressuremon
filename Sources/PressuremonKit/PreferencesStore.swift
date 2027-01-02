import Foundation

public final class PreferencesStore: @unchecked Sendable {
    private let defaults: UserDefaults
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var selectedParentURL: URL? {
        get { defaults.url(forKey: "selectedParentURL") }
        set { defaults.set(newValue, forKey: "selectedParentURL") }
    }

    public var hiddenHostIDs: Set<String> {
        get { Set(defaults.stringArray(forKey: "hiddenHostIDs") ?? []) }
        set { defaults.set(Array(newValue), forKey: "hiddenHostIDs") }
    }

    public var onboardingComplete: Bool {
        get { defaults.bool(forKey: "onboardingComplete") }
        set { defaults.set(newValue, forKey: "onboardingComplete") }
    }

    public var launchAtLoginAfterSetup: Bool {
        get { defaults.object(forKey: "launchAtLoginAfterSetup") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "launchAtLoginAfterSetup") }
    }

    public var notificationsEnabled: Bool {
        get { defaults.object(forKey: "notificationsEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "notificationsEnabled") }
    }

    public var showT3SessionsColumn: Bool {
        get { defaults.object(forKey: "showT3SessionsColumn") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "showT3SessionsColumn") }
    }

    public var t3Servers: [T3SavedServer] {
        get { decoded(forKey: "t3Servers") ?? [] }
        set { encode(newValue, forKey: "t3Servers") }
    }

    public var mutedNotifications: [MutedNotification] {
        get { decoded(forKey: "mutedNotifications") ?? [] }
        set { encode(newValue, forKey: "mutedNotifications") }
    }

    public var redNotificationState: [NotificationKey: RedConditionState]? {
        get { decoded(forKey: "redNotificationState") }
        set { encode(newValue, forKey: "redNotificationState") }
    }

    private func decoded<Value: Decodable>(forKey key: String) -> Value? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
    }

    private func encode(_ value: (some Encodable)?, forKey key: String) {
        defaults.set(value.flatMap { try? JSONEncoder().encode($0) }, forKey: key)
    }
}
