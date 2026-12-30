import Foundation

public struct HardwareMatchRule: Codable, Sendable, Equatable {
    public var sysVendor: String?
    public var productName: String?
    public var cpuContains: String?
    public init(sysVendor: String? = nil, productName: String? = nil, cpuContains: String? = nil) {
        self.sysVendor = sysVendor
        self.productName = productName
        self.cpuContains = cpuContains
    }

    var specificity: Int {
        [sysVendor, productName, cpuContains].compactMap(normalized).count
    }

    func matches(_ hardware: HardwareInfo) -> Bool {
        guard specificity > 0 else { return false }
        if let vendor = normalized(sysVendor), vendor != normalized(hardware.sysVendor) {
            return false
        }
        if let product = normalized(productName), product != normalized(hardware.productName) {
            return false
        }
        if let cpu = normalized(cpuContains) {
            return normalized(hardware.chip)?.contains(cpu) == true
        }
        return true
    }

    private func normalized(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed?.isEmpty == true ? nil : trimmed
    }
}

public struct HardwareCatalogEntry: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var displayName: String
    public var image: String
    public var match: HardwareMatchRule
    public init(id: String, displayName: String, image: String, match: HardwareMatchRule) {
        self.id = id
        self.displayName = displayName
        self.image = image
        self.match = match
    }
}

public struct HardwareCatalog: Sendable {
    public static let shared = bundled()

    public let entries: [HardwareCatalogEntry]
    private let baseURL: URL

    public init(entries: [HardwareCatalogEntry], baseURL: URL) {
        self.entries = entries
        self.baseURL = baseURL
    }

    public init(directoryURL: URL) throws {
        let manifest = try Data(contentsOf: directoryURL.appendingPathComponent("manifest.json"))
        try self.init(
            entries: JSONDecoder().decode([HardwareCatalogEntry].self, from: manifest),
            baseURL: directoryURL
        )
    }

    public func match(_ hardware: HardwareInfo) -> HardwareCatalogEntry? {
        entries.filter { $0.match.matches(hardware) }
            .max { $0.match.specificity < $1.match.specificity }
    }

    public func imageURL(for entry: HardwareCatalogEntry) -> URL? {
        let url = baseURL.appendingPathComponent(entry.image)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private static func bundled() -> HardwareCatalog {
        let codeBundle = Bundle(for: PreferencesStore.self)
        let directories = [
            Bundle.main.resourceURL,
            codeBundle.resourceURL,
            codeBundle.bundleURL.deletingLastPathComponent(),
        ]
        for case let directory? in directories {
            let bundleURL = directory.appendingPathComponent("pressuremon_PressuremonKit.bundle")
            if let resources = Bundle(url: bundleURL)?.resourceURL,
               let catalog = try? HardwareCatalog(
                   directoryURL: resources.appendingPathComponent("HardwareCatalog")
               )
            {
                return catalog
            }
        }
        return HardwareCatalog(entries: [], baseURL: codeBundle.bundleURL)
    }
}
