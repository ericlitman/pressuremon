import AppKit
import PressuremonKit
import SwiftUI

struct HostDrawerView: View {
    let host: HostTelemetry
    let drilldown: HostDrilldown?
    let error: String?
    let isLoading: Bool
    @Binding var processSort: ProcessSort
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(host.osDisplay).font(.caption.weight(.semibold))
                    Text("30-minute CPU").font(.caption2).foregroundStyle(.secondary)
                }
                SparklineView(values: displayedSparkline.values)
                if isLoading {
                    ProgressView().controlSize(.small)
                }
            }
            if let error {
                Text("Unable to load drilldown: \(error)")
                    .font(.caption).foregroundStyle(.red)
            }
            HStack(spacing: 10) {
                Text("Sensors").font(.caption.weight(.semibold))
                sensor(host.sensors.temperatureC.map { String(format: "Die %.1f°C", $0) } ?? "—")
                sensor(host.sensors.powerW.map { String(format: "%.1f W", $0) } ?? "—")
                if let thermal = host.sensors.thermalPressure {
                    Text(thermal).statusPill()
                }
                sensor(host.sensors.swapGB.map { String(format: "Swap %.1f GB", $0) } ?? "—")
            }
            .font(.caption)
            .padding(.vertical, 7)
            if !host.alerts.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Alerts").font(.caption.weight(.semibold))
                    ForEach(host.alerts) { alert in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(alert.status).font(.caption2.weight(.semibold))
                                .foregroundStyle(alert.status == "CRITICAL" ? .red : .orange)
                            Text(alert.summary).font(.caption2).lineLimit(2)
                        }
                    }
                }
            }
            Divider().opacity(0.35)
            HStack {
                Text("Top processes").font(.caption.weight(.semibold))
                Spacer()
                Picker("Sort", selection: $processSort) {
                    Text("CPU").tag(ProcessSort.cpu); Text("Memory").tag(ProcessSort.memory)
                }
                .pickerStyle(.segmented).frame(width: 142)
            }
            HStack { Text("Process"); Spacer(); Text("Runtime"); Text("CPU").frame(
                width: 46,
                alignment: .trailing
            ); Text("Memory").frame(width: 64, alignment: .trailing) }
                .font(.caption2).foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(sortedProcesses) { process in
                        HStack(spacing: 7) {
                            Text(process.name).lineLimit(1)
                            Spacer()
                            Text(process.runtime ?? "—").frame(width: 52, alignment: .trailing)
                            Text(process.cpuPercent.map { "\($0, specifier: "%.1f")%" } ?? "—")
                                .frame(
                                    width: 46,
                                    alignment: .trailing
                                )
                            Text(process.memoryGB.map { "\($0, specifier: "%.1f") GB" } ?? "—")
                                .frame(
                                    width: 64,
                                    alignment: .trailing
                                )
                        }
                        .font(.caption.monospacedDigit())
                        .overlay(alignment: .leading) {
                            Capsule().fill(Color.accentColor.opacity(0.12)).frame(
                                width: CGFloat(min(1, max(0, (process.cpuPercent ?? 0) / 100))) *
                                    210,
                                height: 18
                            )
                        }
                    }
                }
            }
            .frame(maxHeight: 150)
            HStack(spacing: 8) {
                action("Open Netdata", url: host.links.netdata)
                action("SSH", url: host.links.ssh)
                if host.operatingSystem == .macOS {
                    action("Screen Sharing", url: host.links.vnc)
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 12)
        .background {
            RoundedRectangle(cornerRadius: 10).fill(.primary.opacity(0.04))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.08))
        }
    }

    private var sortedProcesses: [PressuremonKit.ProcessInfo] {
        displayedProcesses.sorted {
            let left = processSort == .cpu ? ($0.cpuPercent ?? 0) : ($0.memoryGB ?? 0)
            let right = processSort == .cpu ? ($1.cpuPercent ?? 0) : ($1.memoryGB ?? 0)
            return left == right ? $0.name < $1.name : left > right
        }
    }

    private var displayedSparkline: Sparkline {
        drilldown?.sparkline ?? Sparkline()
    }

    private var displayedProcesses: [PressuremonKit.ProcessInfo] {
        drilldown?.processes ?? []
    }

    private func sensor(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary)
    }

    private func action(_ title: String, url: URL?) -> some View {
        Button(title) {
            if let url {
                NSWorkspace.shared.open(url)
            }
        }.buttonStyle(.bordered)
            .controlSize(.small).disabled(url == nil)
    }
}

enum ProcessSort { case cpu, memory }

private struct SparklineView: View {
    let values: [Double]
    var body: some View {
        Canvas { context, size in
            guard values.count > 1, let low = values.min(), let high = values.max() else { return }
            let span = max(high - low, 1)
            var area = Path(); var line = Path()
            for (index, value) in values.enumerated() {
                let horizontalPosition = size.width * CGFloat(index) / CGFloat(values.count - 1)
                let verticalPosition = 6 + (size.height - 12) * (1 - CGFloat((value - low) / span))
                if index == 0 {
                    line.move(to: CGPoint(x: horizontalPosition, y: verticalPosition)); area
                        .move(to: CGPoint(
                            x: horizontalPosition,
                            y: size.height - 6
                        )); area.addLine(to: CGPoint(x: horizontalPosition, y: verticalPosition))
                } else {
                    line.addLine(to: CGPoint(x: horizontalPosition, y: verticalPosition)); area
                        .addLine(to: CGPoint(
                            x: horizontalPosition,
                            y: verticalPosition
                        ))
                }
            }
            area.addLine(to: CGPoint(x: size.width, y: size.height - 6)); area.closeSubpath()
            context.fill(area, with: .color(.accentColor.opacity(0.11)))
            context.stroke(line, with: .color(.accentColor), lineWidth: 1.75)
        }
        .frame(width: 190, height: 48)
        .overlay(alignment: .bottomTrailing) {
            if let low = values.min(), let high = values.max(), let now = values.last {
                Text(String(format: "min %.0f · peak %.0f · now %.0f", low, high, now))
                    .font(.system(size: 8).monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }
}

private extension View {
    func statusPill() -> some View {
        padding(.horizontal, 7).padding(.vertical, 2)
            .background(.quaternary).clipShape(Capsule())
    }
}
