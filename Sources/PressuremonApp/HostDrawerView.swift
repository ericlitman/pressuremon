import AppKit
import PressuremonKit
import SwiftUI

struct HostDrawerView: View {
    let host: HostTelemetry
    let drilldown: HostDrilldown?
    let error: String?
    let isLoading: Bool
    @Binding var processSort: ProcessSort
    let muteControls: [(metric: NotificationMetric, isMuted: Bool)]
    let onToggleMute: (NotificationMetric) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let error {
                Text("Unable to load drilldown: \(error)")
                    .font(.system(size: 11)).foregroundStyle(Theme.critical)
            }
            if !host.alerts.isEmpty {
                alerts
            }
            CPUHistoryView(sparkline: drilldown?.sparkline ?? Sparkline())
            SensorStrip(sensors: host.sensors)
            ProcessTable(processes: drilldown?.processes ?? [], sort: $processSort)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    linkActions
                    Spacer(minLength: 0)
                    muteActions
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) { linkActions }
                    HStack(spacing: 8) { muteActions }
                }
            }
        }
        .padding(14)
        .background(Theme.surface)
        .overlay { Rectangle().strokeBorder(Theme.hairline) }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(host.osDisplay).font(.system(size: 12, weight: .semibold))
            if isLoading {
                ProgressView().controlSize(.mini)
            }
            Spacer()
            Text(hardwareSummary)
                .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
        }
    }

    private var hardwareSummary: String {
        [
            host.hardware.chip,
            host.hardware.cores.map { "\($0)-core" },
            host.hardware.totalMemoryGB.map { String(format: "%.0f GB", $0) },
        ].compactMap(\.self).joined(separator: " · ")
    }

    private var alerts: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(host.alerts) { alert in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(
                            alert.status == "CRITICAL" ? Theme.critical : Theme.warning
                        )
                        .accessibilityLabel(alert.status.capitalized)
                    Text(alert.summary).lineLimit(2)
                }
                .font(.system(size: 11))
            }
        }
    }

    @ViewBuilder private var linkActions: some View {
        action("Open Netdata", url: host.links.netdata)
        action("SSH", url: host.links.ssh)
        if host.operatingSystem == .macOS {
            action("Screen Sharing", url: host.links.vnc)
        }
    }

    private var muteActions: some View {
        ForEach(muteControls, id: \.metric) { control in
            Button("\(control.isMuted ? "Unmute" : "Mute") \(control.metric.displayName)") {
                onToggleMute(control.metric)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    private func action(_ title: String, url: URL?) -> some View {
        Button(title) {
            if let url {
                NSWorkspace.shared.open(url)
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(url == nil)
    }
}

private struct SensorStrip: View {
    let sensors: Sensors

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                reading("Temp", sensors.temperatureC, "%.1f°C")
                thermalPill
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            reading("Power", sensors.powerW, "%.1f W")
                .frame(maxWidth: .infinity, alignment: .leading)
            reading("Swap", sensors.swapGB, "%.1f GB")
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 5))
    }

    private func reading(_ title: String, _ value: Double?, _ format: String) -> some View {
        HStack(spacing: 6) {
            Text(title).foregroundStyle(Theme.textSecondary)
            Text(value.map { String(format: format, $0) } ?? "—")
                .fontWeight(.semibold).monospacedDigit()
        }
        .font(.system(size: 11))
    }

    @ViewBuilder private var thermalPill: some View {
        if let pressure = sensors.thermalPressure, !pressure.isEmpty,
           pressure.caseInsensitiveCompare("Nominal") != .orderedSame
        {
            let color = pressure.caseInsensitiveCompare("Fair") == .orderedSame
                ? Theme.warning : Theme.critical
            Text(pressure)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(color)
                .padding(.horizontal, 6).padding(.vertical, 1)
                .background(color.opacity(0.16), in: Capsule())
        }
    }
}

enum ProcessSort { case cpu, memory }

private struct ProcessTable: View {
    let processes: [HostProcess]
    @Binding var sort: ProcessSort

    var body: some View {
        VStack(spacing: 0) {
            row(
                name: Text("Top Processes").fontWeight(.semibold),
                cpu: sortButton("CPU", .cpu),
                memory: sortButton("Memory", .memory),
                runtime: Text("Runtime").foregroundStyle(Theme.textSecondary)
            )
            .font(.system(size: 11))
            .overlay(alignment: .bottom) { Theme.hairline.frame(height: 1) }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(sortedProcesses) { process in
                        row(
                            name: Text(process.name),
                            cpu: Text(process.cpuPercent
                                .map { String(format: "%.1f%%", $0) } ?? "—")
                                .foregroundStyle(
                                    UtilizationTone(percent: process.cpuPercent).textColor
                                ),
                            memory: Text(
                                process.memoryGB.map { String(format: "%.1f GB", $0) } ?? "—"
                            ),
                            runtime: Text(process.runtime ?? "—")
                                .foregroundStyle(Theme.textSecondary)
                        )
                        .font(.system(size: 11).monospacedDigit())
                    }
                }
            }
            .frame(height: 132)
        }
    }

    private func row(
        name: some View, cpu: some View, memory: some View, runtime: some View
    ) -> some View {
        HStack(spacing: 8) {
            name.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            cpu.frame(width: 58, alignment: .trailing)
            memory.frame(width: 70, alignment: .trailing)
            runtime.frame(width: 70, alignment: .trailing)
        }
        .frame(height: 22)
    }

    private func sortButton(_ title: String, _ key: ProcessSort) -> some View {
        Button { sort = key } label: {
            HStack(spacing: 3) {
                if sort == key {
                    Image(systemName: "arrowtriangle.down.fill").font(.system(size: 6))
                }
                Text(title)
            }
            .foregroundStyle(sort == key ? Theme.textPrimary : Theme.textSecondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(sort == key ? .isSelected : [])
    }

    private var sortedProcesses: [HostProcess] {
        processes.sorted {
            let left = sort == .cpu ? ($0.cpuPercent ?? 0) : ($0.memoryGB ?? 0)
            let right = sort == .cpu ? ($1.cpuPercent ?? 0) : ($1.memoryGB ?? 0)
            return left == right ? $0.name < $1.name : left > right
        }
    }
}

private struct CPUHistoryView: View {
    let sparkline: Sparkline

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text("30-min CPU").font(.system(size: 11, weight: .semibold))
                Spacer()
                if let low = values.min(), let peak = values.max(), let now = values.last {
                    Text(String(format: "min %.0f%% · peak %.0f%% · now %.0f%%", low, peak, now))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            HStack(spacing: 8) {
                plot
                VStack(alignment: .leading) {
                    axisLabel(String(format: "%.0f%%", ceiling))
                    Spacer()
                    axisLabel(String(format: "%.0f%%", ceiling / 2))
                    Spacer()
                    axisLabel("0%")
                }
                .padding(.vertical, -6)
                .frame(width: 30, alignment: .leading)
            }
            .frame(height: 62)
            HStack {
                axisLabel("-30m")
                Spacer()
                axisLabel("-15m")
                Spacer()
                axisLabel("now")
            }
            .padding(.trailing, 38)
        }
    }

    private var values: [Double] {
        sparkline.values
    }

    private func position(of index: Int) -> Double {
        guard let timestamps = sparkline.timestamps, timestamps.count == values.count,
              let start = sparkline.windowStart, let end = sparkline.windowEnd, start < end
        else { return values.count > 1 ? Double(index) / Double(values.count - 1) : 1 }
        return min(max((timestamps[index] - start) / (end - start), 0), 1)
    }

    private var ceiling: Double {
        let peak = values.max() ?? 0
        return [10, 20, 40, 60, 80].first { $0 >= peak * 1.12 } ?? 100
    }

    private var plot: some View {
        Canvas { context, size in
            for fraction in [0, 0.5, 1] {
                let height = min(size.height * fraction, size.height - 1)
                context.fill(
                    Path(CGRect(x: 0, y: height, width: size.width, height: 1)),
                    with: .color(Theme.hairline)
                )
            }
            let points = values.enumerated().map { index, value in
                CGPoint(x: size.width * position(of: index),
                        y: size.height * (1 - value / ceiling))
            }
            guard let first = points.first, let last = points.last else { return }
            guard points.count > 1 else {
                let dot = CGRect(x: first.x - 2, y: first.y - 2, width: 4, height: 4)
                context.fill(Path(ellipseIn: dot), with: .color(Theme.bar))
                return
            }
            var line = Path()
            line.addLines(points)
            var area = line
            area.addLine(to: CGPoint(x: last.x, y: size.height))
            area.addLine(to: CGPoint(x: first.x, y: size.height))
            area.closeSubpath()
            context.fill(area, with: .color(Theme.bar.opacity(0.14)))
            context.stroke(line, with: .color(Theme.bar), lineWidth: 1.5)
        }
        .accessibilityLabel("CPU over 30 minutes")
    }

    private func axisLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9.5, design: .monospaced))
            .foregroundStyle(Theme.textMuted)
    }
}
