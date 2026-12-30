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

    public var showT3SessionsColumn: Bool {
        get { defaults.bool(forKey: "showT3SessionsColumn") }
        set { defaults.set(newValue, forKey: "showT3SessionsColumn") }
    }

    public var t3AutoEnabledOnce: Bool {
        get { defaults.bool(forKey: "t3AutoEnabledOnce") }
        set { defaults.set(newValue, forKey: "t3AutoEnabledOnce") }
    }

    public var t3Servers: [T3SavedServer] {
        get {
            defaults.data(forKey: "t3Servers")
                .flatMap { try? JSONDecoder().decode([T3SavedServer].self, from: $0) } ?? []
        }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: "t3Servers") }
    }
}
