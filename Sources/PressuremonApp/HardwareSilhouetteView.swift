import AppKit
import PressuremonKit
import SwiftUI
import UniformTypeIdentifiers

struct HardwareSilhouetteView: View {
    private let identity: HardwareIdentity
    private let size: CGSize

    init(operatingSystem: HostOS, hardware: HardwareInfo, fallbackName: String, size: CGSize) {
        identity = HardwareIdentity(
            operatingSystem: operatingSystem, hardware: hardware, fallbackName: fallbackName
        )
        self.size = size
    }

    init(host: HostTelemetry, size: CGSize) {
        identity = HardwareIdentity(host)
        self.size = size
    }

    init(host: DiscoveredHost, size: CGSize) {
        identity = HardwareIdentity(host)
        self.size = size
    }

    var body: some View {
        Group {
            if let image = identity.image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: "server.rack")
                    .font(.system(size: size.height * 0.7, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .frame(width: size.width, height: size.height)
        .accessibilityLabel(identity.displayName)
    }
}

@MainActor
struct HardwareIdentity {
    let displayName: String
    let image: NSImage?

    private static let catalogImages = Dictionary(
        uniqueKeysWithValues: HardwareCatalog.shared.entries.map { entry in
            (entry.id, HardwareCatalog.shared.imageURL(for: entry).flatMap(NSImage.init))
        }
    )

    init(_ host: HostTelemetry) {
        self.init(operatingSystem: host.operatingSystem, hardware: host.hardware,
                  fallbackName: host.displayName)
    }

    init(_ host: DiscoveredHost) {
        self.init(operatingSystem: host.operatingSystem, hardware: host.hardware,
                  fallbackName: host.nodeName)
    }

    init(operatingSystem: HostOS, hardware: HardwareInfo, fallbackName: String) {
        if let entry = HardwareCatalog.shared.match(hardware) {
            displayName = entry.displayName
            image = Self.catalogImages[entry.id] ?? nil
        } else if operatingSystem == .macOS {
            let type = Self.appleType(for: hardware.productCode)
            displayName = type?.localizedDescription ?? fallbackName
            image = NSWorkspace.shared.icon(for: type ?? .item)
        } else {
            displayName = "Linux server"
            image = nil
        }
    }

    private static func appleType(for productCode: String?) -> UTType? {
        if let productCode, !productCode.isEmpty,
           let type = UTType(
               tag: productCode,
               tagClass: UTTagClass(rawValue: "com.apple.device-model-code"),
               conformingTo: nil
           ),
           !type.isDynamic
        {
            return type
        }
        return UTType("com.apple.mac")
    }
}
