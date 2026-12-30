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
}
