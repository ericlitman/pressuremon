import PressuremonKit
import SwiftUI

struct NotificationSettingsView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack {
            Text("Notifications")
            Spacer()
            if model.notificationAuthorization == .denied {
                Button("Allow in System Settings…") { model.openSystemNotificationSettings() }
                    .buttonStyle(.bordered)
            } else {
                Toggle("Notifications", isOn: Binding(
                    get: { model.notificationsEnabled },
                    set: { model.setNotificationsEnabled($0) }
                ))
                .labelsHidden().toggleStyle(.switch).controlSize(.small).tint(Theme.action)
            }
        }
        .padding(.horizontal, 12).frame(minHeight: 38)
        if model.isNotificationMonitoringActive, !model.activeMutedNotifications.isEmpty {
            ViewThatFits(in: .vertical) {
                mutedPills
                ScrollView { mutedPills }.frame(maxHeight: 50)
            }
        }
    }

    private var mutedPills: some View {
        FlowLayout(spacing: 6) {
            ForEach(model.activeMutedNotifications) { item in
                MutedPill(
                    title: "\(model.displayName(forMuted: item)) \(item.key.metric.displayName)"
                ) {
                    model.unmuteNotification(item.key)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12).padding(.bottom, 10)
    }
}

private struct MutedPill: View {
    let title: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "bell.slash").font(.system(size: 10))
                Text(title).font(.system(size: 11)).lineLimit(1)
                Image(systemName: "xmark").font(.system(size: 7.5, weight: .semibold))
                    .opacity(isHovered ? 1 : 0.65)
            }
            .foregroundStyle(isHovered ? Theme.textPrimary : Theme.textSecondary)
            .padding(.leading, 8).padding(.trailing, 7)
            .frame(height: 22)
            .background(isHovered ? Theme.pillHover : Theme.hover, in: Capsule())
            .overlay { Capsule().strokeBorder(Theme.hairline) }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("Unmute")
        .accessibilityLabel("Unmute \(title)")
    }
}

private struct FlowLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(
        proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()
    ) -> CGSize {
        let frames = frames(for: subviews, width: proposal.width ?? .infinity)
        return CGSize(
            width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0
        )
    }

    func placeSubviews(
        in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()
    ) {
        for (subview, frame) in zip(subviews, frames(for: subviews, width: bounds.width)) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func frames(for subviews: Subviews, width: CGFloat) -> [CGRect] {
        var origin = CGPoint.zero
        var rowHeight: CGFloat = 0
        return subviews.map { subview in
            let ideal = subview.sizeThatFits(.unspecified)
            let size = CGSize(width: min(ideal.width, width), height: ideal.height)
            if origin.x > 0, origin.x + size.width > width {
                origin = CGPoint(x: 0, y: origin.y + rowHeight + spacing)
                rowHeight = 0
            }
            defer {
                origin.x += size.width + spacing
                rowHeight = max(rowHeight, size.height)
            }
            return CGRect(origin: origin, size: size)
        }
    }
}
