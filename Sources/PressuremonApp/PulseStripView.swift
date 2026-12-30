import PressuremonKit
import SwiftUI

struct PulseStripView: View {
    @ObservedObject var model: AppModel
    @State private var processSort = ProcessSort.cpu
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Pressuremon").font(.title3.weight(.semibold))
                Text("\(liveCount)/\(visibleHosts.count) live")
                    .font(.caption.monospacedDigit()).padding(
                        .horizontal,
                        8
                    ).padding(.vertical, 4).background(.quaternary).clipShape(Capsule())
                Spacer()
                Button { Task { await model.refresh() } } label: {
                    Image(systemName: "arrow.clockwise")
                        .rotationEffect(.degrees(model.isRefreshing ? 360 : 0))
                }
                .buttonStyle(.borderless).disabled(model.isRefreshing)
                Button {
                    model.onboarding = true
                    Task { await model.refresh() }
                } label: { Image(systemName: "gearshape") }
                    .buttonStyle(.borderless)
            }
            .padding(.bottom, 12)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(visibleHosts) { host in
                        VStack(spacing: 0) {
                            HostPulseRow(host: host, expanded: model.expandedID == host.id) {
                                model.expand(host)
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
                            Divider().opacity(0.25)
                        }
                        .contentShape(Rectangle())
                    }
                }
            }
            HStack {
                if let error = model.lastError {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(error).lineLimit(1)
                } else if let lastUpdated = model.lastUpdated {
                    Text(updatedText(lastUpdated))
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 8)
        }
    }

    private var visibleHosts: [HostTelemetry] {
        model.snapshot.hosts.filter {
            !model.hiddenHostIDs.contains($0.id) && !model.hiddenHostIDs.contains($0.nodeName)
        }
    }

    private var liveCount: Int {
        visibleHosts.filter { $0.status == .reachable }.count
    }

    private func updatedText(_ date: Date) -> String {
        let relative = RelativeDateTimeFormatter()
        relative.unitsStyle = .short
        return "Updated " + relative.localizedString(for: date, relativeTo: .now)
    }
}

private struct HostPulseRow: View {
    let host: HostTelemetry
    let expanded: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                HardwareSilhouetteView(host: host)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(host.displayName).font(.callout.weight(.semibold))
                        Text(host.status.rawValue.capitalized).font(.caption2)
                            .foregroundStyle(statusColor).padding(
                                .horizontal,
                                6
                            ).padding(.vertical, 2).background(statusColor.opacity(0.12))
                            .clipShape(Capsule())
                    }
                    Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                MetricColumn(
                    title: "CPU",
                    value: host.cpu.percent,
                    detail: host.cpu.value.map { String(format: "load %.1f", $0) },
                    warning: false
                )
                MetricColumn(
                    title: "Memory",
                    value: host.memory.percent,
                    detail: gb(host.memory.usedGB, host.memory.totalGB),
                    warning: (host.memory.percent ?? 0) >= 80
                )
                MetricColumn(
                    title: "Disk /",
                    value: host.disk.percentUsed,
                    detail: host.disk.freeGB.map { String(format: "%.0f GB free", $0) },
                    warning: (host.disk.percentUsed ?? 0) >= 80
                )
                if !host.alerts.isEmpty {
                    Text("\(host.alerts.count)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(host.alerts
                            .contains { $0.status == "CRITICAL" } ? .red : .orange)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background((host.alerts.contains { $0.status == "CRITICAL" } ? Color
                                .red : .orange).opacity(0.13))
                        .clipShape(Capsule())
                }
                Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 9)
        }
        .buttonStyle(.plain)
    }

    private var statusColor: Color {
        host.status == .reachable ? .green : host.status == .stale ? .orange : .secondary
    }

    private var subtitle: String {
        let model = HardwareSilhouetteView.displayName(for: host)
        return [
            model == host.displayName ? nil : model,
            host.hardware.chip,
            host.hardware.cores.map { "\($0)c" },
            host.hardware.totalMemoryGB.map { String(format: "%.0f GB", $0) },
        ].compactMap(\.self).joined(separator: " · ")
    }

    private func gb(_ used: Double?, _ total: Double?) -> String? {
        guard let used,
              let total
        else { return nil
        }; return String(format: "%.1f / %.0f GB", used, total)
    }
}

private struct MetricColumn: View {
    let title: String
    let value: Double?
    let detail: String?
    let warning: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value.map { "\($0, specifier: "%.0f")%" } ?? "—")
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(warning ? .orange : .primary)
            Text(detail ?? "—").font(.system(size: 9).monospacedDigit()).foregroundStyle(.secondary)
                .lineLimit(1)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    Capsule().fill(warning ? Color.orange : Color.accentColor)
                        .frame(width: geometry.size.width * CGFloat(min(
                            1,
                            max(0, (value ?? 0) / 100)
                        )))
                }
            }
            .frame(width: 66, height: 3.5)
        }
        .frame(width: 74, alignment: .leading)
    }
}
