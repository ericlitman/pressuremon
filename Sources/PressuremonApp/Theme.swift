import SwiftUI

enum Theme {
    static let canvas = Color(hex: 0x131417)
    static let surface = Color(hex: 0x18191D)
    static let hover = Color(hex: 0x1F2128)
    static let pillHover = Color(hex: 0x2A2D35)
    static let hairline = Color(hex: 0x272A32)
    static let onboardingCanvas = Color(hex: 0x16171A)

    static let textPrimary = Color(hex: 0xF2F3F5)
    static let textSecondary = Color(hex: 0xA2A7B3)
    static let textMuted = Color(hex: 0x7C8290)

    static let bar = Color(hex: 0x8197AE)
    static let warning = Color(hex: 0xF2B552)
    static let critical = Color(hex: 0xFF6F66)
    static let success = Color(hex: 0x4CC987)
    static let action = Color(hex: 0x0B6FE4)
}

enum UtilizationTone {
    case normal, warning, critical

    init(percent: Double?) {
        switch percent ?? 0 {
        case 90...: self = .critical
        case 80...: self = .warning
        default: self = .normal
        }
    }

    var textColor: Color {
        switch self {
        case .normal: Theme.textPrimary
        case .warning: Theme.warning
        case .critical: Theme.critical
        }
    }

    var barColor: Color {
        self == .normal ? Theme.bar : textColor
    }
}

extension View {
    func settingsCard() -> some View {
        background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Theme.hairline, lineWidth: 1)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

private extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double(hex >> 16 & 0xFF) / 255,
            green: Double(hex >> 8 & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

func sectionTitle(_ title: String) -> some View {
    Text(title)
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(Theme.textSecondary)
}

func statusCapsule(_ text: String, isReachable: Bool) -> some View {
    HStack(spacing: 5) {
        Circle().fill(isReachable ? Theme.success : Theme.textMuted).frame(width: 6, height: 6)
        Text(text)
    }
    .font(.system(size: 10.5)).foregroundStyle(Theme.textSecondary)
    .padding(.horizontal, 7).padding(.vertical, 2)
    .background(Theme.hover, in: Capsule())
}

func settingsToggle(_ title: String, isOn: Binding<Bool>) -> some View {
    HStack {
        Text(title)
        Spacer()
        Toggle(title, isOn: isOn)
            .labelsHidden().toggleStyle(.switch).controlSize(.small).tint(Theme.action)
    }
    .padding(.horizontal, 12).frame(minHeight: 38)
}
