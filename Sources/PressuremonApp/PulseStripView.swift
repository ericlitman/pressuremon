import PressuremonKit
import SwiftUI

private enum PanelColumns {
    static let metric: CGFloat = 92
    static let sessions: CGFloat = 80
    static let alert: CGFloat = 24
    static let spacing: CGFloat = 10
    static let inset: CGFloat = 14
}

struct PulseStripView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var t3Sessions: T3SessionsModel
    @State private var processSort = ProcessSort.cpu

    var body: some View {
        VStack(spacing: 0) {
            topBar
            columnHeader
            hostList
            footer
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Text("Pressuremon").font(.system(size: 13, weight: .semibold))
            Text("\(liveCount)/\(visibleHosts.count) live")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(Theme.hover, in: Capsule())
            Spacer()
            Button {
                t3Sessions.updatePolling()
                Task { await model.refresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .symbolEffect(.rotate, isActive: model.isRefreshing)
            }
            .disabled(model.isRefreshing)
            .accessibilityLabel("Refresh")
            Button { model.openSettings() } label: { Image(systemName: "gearshape") }
                .accessibilityLabel("Settings")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, PanelColumns.inset)
        .frame(height: 42)
    }

    private var columnHeader: some View {
        HStack(spacing: PanelColumns.spacing) {
            Text("HOST").frame(maxWidth: .infinity, alignment: .leading)
            ForEach(["CPU", "MEMORY", "DISK /"], id: \.self) { title in
                Text(title).frame(width: PanelColumns.metric, alignment: .leading)
            }
            if t3Sessions.showsColumn {
                Text("T3 SESSIONS").frame(width: PanelColumns.sessions, alignment: .leading)
            }
            Color.clear.frame(width: PanelColumns.alert, height: 1)
        }
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(Theme.textSecondary)
        .padding(.horizontal, PanelColumns.inset)
        .frame(height: 25)
        .background(Theme.surface)
        .overlay(alignment: .bottom) { Theme.hairline.frame(height: 1) }
    }

    private var hostList: some View {
        let sessions = t3Sessions.showsColumn
            ? t3Sessions.snapshot.aggregateSessions(hosts: model.snapshot.hosts) : nil
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(visibleHosts) { host in
                        VStack(spacing: 0) {
                            HostPulseRow(
                                host: host,
                                sessions: sessions.map { $0[host.id] ?? .unavailable },
                                expanded: model.expandedID == host.id
                            ) {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    model.toggleExpanded(host.id)
                                } completion: {
                                    if model.expandedID == host.id {
                                        withAnimation { proxy.scrollTo(host.id, anchor: .bottom) }
                                    }
                                }
                            }
                            if model.expandedID == host.id {
                                HostDrawerView(
                                    host: host,
                                    drilldown: model.drilldowns[host.id],
                                    error: model.drilldownErrors[host.id],
                                    isLoading: model.loadingIDs.contains(host.id),
                                    processSort: $processSort
                                )
                            }
                        }
                        .id(host.id)
                    }
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 5) {
            if let error = model.lastError {
                Image(systemName: "exclamationmark.triangle.fill")
                Text(error).lineLimit(1).help(error)
            } else if let lastUpdated = model.lastUpdated {
                TimelineView(.periodic(from: lastUpdated, by: 1)) { context in
                    Text(updatedText(lastUpdated, now: context.date))
                }
            }
        }
        .font(.system(size: 10.5).monospacedDigit())
        .foregroundStyle(model.lastError == nil ? Theme.textMuted : Theme.warning)
        .padding(.horizontal, PanelColumns.inset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 28)
        .overlay(alignment: .top) { Theme.hairline.frame(height: 1) }
    }

    private var visibleHosts: [HostTelemetry] {
        model.snapshot.hosts.filter { !model.isHidden(id: $0.id, nodeName: $0.nodeName) }
    }

    private var liveCount: Int {
        visibleHosts.filter { $0.status == .reachable }.count
    }

    private func updatedText(_ date: Date, now: Date) -> String {
        let relative = RelativeDateTimeFormatter()
        relative.unitsStyle = .short
        relative.dateTimeStyle = .named
        return "Updated " + relative.localizedString(for: date, relativeTo: max(now, date))
    }
}

private struct HostPulseRow: View {
    let host: HostTelemetry
    let sessions: T3HostSessionState?
    let expanded: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: PanelColumns.spacing) {
                HardwareSilhouetteView(host: host, size: CGSize(width: 32, height: 26))
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(host.displayName)
                            .font(.system(size: 12.5, weight: .semibold))
                            .lineLimit(1)
                        statusPill
                    }
                    Text(HardwareIdentity(host).displayName)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                MetricCell(
                    title: "CPU",
                    percent: host.cpu.percent,
                    detail: host.cpu.value.map { String(format: "load %.1f", $0) }
                )
                MetricCell(title: "Memory", percent: host.memory.percent, detail: memoryDetail)
                MetricCell(
                    title: "Disk /",
                    percent: host.disk.percentUsed,
                    detail: host.disk.freeGB.map { String(format: "%.0f GB free", $0) }
                )
                if let sessions {
                    SessionCell(state: sessions)
                }
                Color.clear
                    .frame(width: PanelColumns.alert)
                    .overlay(alignment: .trailing) { AlertBadge(alerts: host.alerts) }
            }
            .padding(.horizontal, PanelColumns.inset)
            .frame(height: 43)
            .background(isHovered || expanded ? Theme.hover : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
        Theme.hairline.frame(height: 1)
    }

    @ViewBuilder private var statusPill: some View {
        if host.status != .reachable {
            let color = host.status == .stale ? Theme.warning : Theme.textMuted
            Text(host.status.rawValue.capitalized)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(color)
                .fixedSize()
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(color.opacity(0.14), in: Capsule())
        }
    }

    private var memoryDetail: String? {
        guard let used = host.memory.usedGB, let total = host.memory.totalGB else { return nil }
        return String(format: "%.1f / %.0f GB", used, total)
    }
}

private struct MetricCell: View {
    let title: String
    let percent: Double?
    let detail: String?

    var body: some View {
        let tone = UtilizationTone(percent: percent)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(percentText)
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(tone.textColor)
                    .frame(width: 34, alignment: .leading)
                MicroBar(fraction: (percent ?? 0) / 100, color: tone.barColor)
            }
            Text(detail ?? "—")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
        }
        .frame(width: PanelColumns.metric, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue([percentText, detail].compactMap(\.self).joined(separator: ", "))
    }

    private var percentText: String {
        percent.map { String(format: "%.0f%%", $0) } ?? "—"
    }
}

private struct SessionCell: View {
    let state: T3HostSessionState

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: isActive ? .semibold : .regular).monospacedDigit())
            .foregroundStyle(isActive ? Theme.textPrimary : Theme.textMuted)
            .frame(width: PanelColumns.sessions, alignment: .leading)
            .accessibilityLabel("T3 Sessions")
            .accessibilityValue(text)
    }

    private var text: String {
        switch state {
        case let .count(count): "\(count)"
        case .unavailable: "—"
        }
    }

    private var isActive: Bool {
        state != .count(0) && state != .unavailable
    }
}

private struct MicroBar: View {
    let fraction: Double
    let color: Color

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Theme.hairline
                color.frame(width: geometry.size.width * min(1, max(0, fraction)))
            }
        }
        .frame(height: 4)
        .clipShape(RoundedRectangle(cornerRadius: 1))
    }
}

private struct AlertBadge: View {
    let alerts: [HostAlert]

    var body: some View {
        if !alerts.isEmpty {
            let color = alerts.contains { $0.status == "CRITICAL" }
                ? Theme.critical : Theme.warning
            Text("\(alerts.count)")
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundStyle(color)
                .fixedSize()
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(color.opacity(0.16), in: Capsule())
                .accessibilityLabel("\(alerts.count) alerts")
        }
    }
}
