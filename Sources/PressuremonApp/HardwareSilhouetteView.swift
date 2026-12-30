import AppKit
import PressuremonKit
import SwiftUI
import UniformTypeIdentifiers

struct HardwareSilhouetteView: View {
    let host: HostTelemetry

    var body: some View {
        Group {
            if host.operatingSystem == .linux {
                Image(systemName: "server.rack")
                    .font(.system(size: 27, weight: .medium))
                    .foregroundStyle(.primary)
            } else {
                Image(nsImage: hardwareImage)
                    .resizable()
                    .scaledToFit()
            }
        }
        .frame(width: 42, height: 34)
        .accessibilityLabel(Self.displayName(for: host))
    }

    static func displayName(for host: HostTelemetry) -> String {
        if host.operatingSystem == .linux {
            return "Linux server"
        }
        return resolvedType(for: host)?.localizedDescription ?? host.hardware.model ?? host
            .displayName
    }

    private var hardwareImage: NSImage {
        let fallback = UTType("com.apple.xserve") ?? .item
        return NSWorkspace.shared.icon(for: Self.resolvedType(for: host) ?? fallback)
    }

    private static func resolvedType(for host: HostTelemetry) -> UTType? {
        if let productCode = host.hardware.productCode, !productCode.isEmpty,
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
