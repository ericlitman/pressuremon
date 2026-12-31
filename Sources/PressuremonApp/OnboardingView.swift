import PressuremonKit
import SwiftUI

struct OnboardingView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            header
            if let error = model.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11)).foregroundStyle(Theme.critical)
                    .lineLimit(1).help(error)
                    .padding(.horizontal, 18).padding(.bottom, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            switch model.setupState.phase {
            case .discovering:
                DiscoveringView(model: model)
            case .ready:
                if let candidate = model.selectedCandidate {
                    FleetReadyView(model: model, candidate: candidate)
                }
            case .manual:
                ManualConnectView(model: model)
            }
        }
        .font(.system(size: 13))
    }

    private var header: some View {
        HStack(spacing: 8) {
            if model.setupState.phase == .manual {
                Button { model.backFromManual() } label: { Image(systemName: "chevron.left") }
                    .accessibilityLabel("Back")
                Text("Connect Manually")
            } else {
                Text("Pressuremon")
            }
            Spacer()
            Button { model.closeOnboarding() } label: { Image(systemName: "xmark") }
                .accessibilityLabel("Close")
        }
        .font(.system(size: 14, weight: .semibold))
        .buttonStyle(.borderless)
        .padding(.horizontal, 18)
        .frame(height: 48)
    }
}

private struct DiscoveringView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 14) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 38))
                    .foregroundStyle(Theme.textSecondary)
                    .symbolEffect(.variableColor.iterative, isActive: !isFinished)
                Text(isFinished ? "No Netdata server found" : "Looking for your hosts")
                    .font(.system(size: 15, weight: .semibold))
            }
            .frame(maxHeight: .infinity)
            VStack(spacing: 0) {
                probeRow("This Mac", symbol: "desktopcomputer", result: localResult)
                Theme.hairline.frame(height: 1).padding(.leading, 60)
                probeRow("Tailscale", symbol: "circle.grid.3x3.fill", result: tailscaleResult)
            }
            .onboardingCard()
            HStack(spacing: 8) {
                Spacer()
                Button("Connect Manually…") { model.setupState.phase = .manual }
                    .buttonStyle(.bordered)
                if isFinished {
                    Button("Try Again") { Task { await model.refresh() } }
                        .buttonStyle(.borderedProminent).tint(Theme.action)
                }
            }
            .padding(12)
        }
    }

    private var isFinished: Bool {
        model.setupState.discoveryFinished
    }

    private var localResult: String {
        switch model.setupState.localProbe {
        case .probing: "Checking…"
        case let .found(count): count == 1 ? "1 host" : "\(count) hosts"
        case .none, .unavailable: "Not running"
        }
    }

    private var tailscaleResult: String {
        switch model.setupState.tailscaleProbe {
        case .probing: "Checking…"
        case let .found(count): count == 1 ? "1 server" : "\(count) servers"
        case .none: "No servers"
        case .unavailable: "Not available"
        }
    }

    private func probeRow(_ name: String, symbol: String, result: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 16)).foregroundStyle(Theme.textSecondary)
                .frame(width: 40)
            Text(name).fontWeight(.medium)
            Spacer()
            Text(result).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
        }
        .padding(.leading, 10).padding(.trailing, 12)
        .frame(height: 40)
    }
}

private struct FleetReadyView: View {
    @ObservedObject var model: AppModel
    let candidate: DiscoveryCandidate

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                sourceMenu
                Spacer()
                Button("Select All") { model.selectAllHosts(for: candidate) }
                    .disabled(includedCount == hosts.count)
                Button("Select None") { model.selectNoHosts(for: candidate) }
                    .disabled(includedCount == 0)
            }
            .buttonStyle(.borderless)
            .font(.system(size: 12))
            .padding(.leading, 12).padding(.trailing, 18)
            .frame(height: 32)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(hosts) { host in
                        HostSelectionRow(host: host, isIncluded: isIncluded(host)) {
                            model.setHostIncluded(host, !isIncluded(host))
                        }
                    }
                }
                .onboardingCard()
            }
            .scrollBounceBehavior(.basedOnSize)
            bottomBar
        }
    }

    private var sourceMenu: some View {
        Menu {
            Picker("Netdata server", selection: Binding(
                get: { model.setupState.selectedCandidateID },
                set: { model.selectCandidate($0) }
            )) {
                ForEach(model.setupState.candidates) { candidate in
                    Button {} label: {
                        Text(candidate.displayTitle)
                        Text(candidate.baseURL.absoluteString)
                    }
                    .tag(Optional(candidate.id))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            Button("Connect Manually…") { model.setupState.phase = .manual }
        } label: {
            Text(candidate.displayTitle).font(.system(size: 13, weight: .medium))
        }
        .menuStyle(.button)
        .fixedSize()
    }

    private var bottomBar: some View {
        HStack {
            Toggle("Launch at login", isOn: Binding(
                get: { model.setupState.launchAtLogin },
                set: { model.setLaunchAtLogin($0) }
            ))
            .toggleStyle(.switch)
            .controlSize(.mini)
            .tint(Theme.textMuted)
            .foregroundStyle(Theme.textSecondary)
            Spacer()
            Button(monitorTitle) {
                model.startMonitoring(candidate)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.action)
            .disabled(includedCount == 0)
        }
        .padding(.horizontal, 18)
        .frame(height: 54)
    }

    private var hosts: [DiscoveredHost] {
        candidate.discoveredHosts
    }

    private var includedCount: Int {
        hosts.filter(isIncluded).count
    }

    private var monitorTitle: String {
        switch includedCount {
        case 0: "Monitor Hosts"
        case 1: "Monitor 1 Host"
        default: "Monitor \(includedCount) Hosts"
        }
    }

    private func isIncluded(_ host: DiscoveredHost) -> Bool {
        !model.isHidden(id: host.id, nodeName: host.nodeName)
    }
}

struct HostSelectionRow: View {
    let host: DiscoveredHost
    let isIncluded: Bool
    var silhouetteSize = CGSize(width: 40, height: 32)
    var leadingPadding: CGFloat = 10
    var dividerLeadingInset: CGFloat = 60
    var detailFontSize: CGFloat = 12
    var showBottomDivider = true
    var useAccentCheckmark = false
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Group {
                    HardwareSilhouetteView(host: host, size: silhouetteSize)
                        .saturation(isIncluded ? 1 : 0.3)
                    Text(host.nodeName).fontWeight(.medium).lineLimit(1)
                }
                .opacity(isIncluded ? 1 : 0.42)
                Spacer()
                Text(HardwareIdentity(host).displayName)
                    .font(.system(size: detailFontSize)).foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                Image(systemName: isIncluded ? "checkmark.circle.fill" : "circle")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(
                        isIncluded ? Theme.textPrimary : Theme.textMuted,
                        useAccentCheckmark ? Theme.action : .white.opacity(0.17)
                    )
                    .font(.system(size: 15))
            }
            .padding(.leading, leadingPadding).padding(.trailing, 12)
            .frame(height: 38)
            .background(isHovered ? Theme.hover : .clear)
            .overlay(alignment: .bottom) {
                if showBottomDivider {
                    Theme.hairline.frame(height: 1).padding(.leading, dividerLeadingInset)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(isIncluded ? .isSelected : [])
    }
}

struct ManualConnectView: View {
    @ObservedObject var model: AppModel
    var showBackButton = true
    var useSettingsStyle = false
    @FocusState private var isAddressFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            addressRow
            answer
            Spacer()
            HStack {
                if showBackButton {
                    Button("Back") { model.backFromManual() }.buttonStyle(.bordered)
                }
                Spacer()
                Button("Connect") { model.connectManualCandidate() }
                    .buttonStyle(.borderedProminent).tint(Theme.action)
                    .disabled(state.manualProbedCandidate == nil)
            }
            .padding(useSettingsStyle ? 0 : 12)
        }
        .onAppear { isAddressFocused = true }
        .onChange(of: state.manualURL) { model.clearManualProbe() }
    }

    @ViewBuilder private var addressRow: some View {
        let row = HStack(spacing: 14) {
            Text("Address").foregroundStyle(Theme.textSecondary)
            TextField("studio2:19999", text: $model.setupState.manualURL)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .focused($isAddressFocused)
                .onSubmit(submit)
                .onExitCommand { model.backFromManual() }
            Button("Check") { model.probeManualServer() }
                .buttonStyle(.bordered)
                .disabled(state.manualURL.isEmpty || state.isProbingManual)
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
        if useSettingsStyle {
            row.settingsCard()
        } else {
            row.onboardingCard()
        }
    }

    private var state: OnboardingState {
        model.setupState
    }

    @ViewBuilder private var answer: some View {
        let inset: CGFloat = useSettingsStyle ? 4 : 26
        if state.isProbingManual {
            ProgressView().controlSize(.small).padding(.horizontal, inset)
        } else if let error = state.manualError {
            Label(error, systemImage: "exclamationmark.circle")
                .font(.system(size: 12)).foregroundStyle(Theme.critical)
                .padding(.horizontal, inset)
        } else if let candidate = state.manualProbedCandidate {
            ServerPreviewRow(candidate: candidate, useSettingsStyle: useSettingsStyle)
        }
    }

    private func submit() {
        if state.manualProbedCandidate == nil {
            model.probeManualServer()
        } else {
            model.connectManualCandidate()
        }
    }
}

struct ServerPreviewRow: View {
    let candidate: DiscoveryCandidate
    var useSettingsStyle = false

    var body: some View {
        let row = HStack(spacing: 10) {
            if let server = candidate.serverHost {
                HardwareSilhouetteView(host: server, size: CGSize(width: 40, height: 32))
                VStack(alignment: .leading, spacing: 1) {
                    Text(server.nodeName).fontWeight(.medium)
                    Text(HardwareIdentity(server).displayName)
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
            } else {
                HardwareSilhouetteView(
                    operatingSystem: .unknown, hardware: .init(),
                    fallbackName: candidate.displayTitle, size: CGSize(width: 40, height: 32)
                )
                Text(candidate.displayTitle).fontWeight(.medium)
            }
            Spacer()
            Text(hostCount).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            Image(systemName: "checkmark").foregroundStyle(Theme.success)
        }
        .lineLimit(1)
        .padding(.leading, 10).padding(.trailing, 14)
        .frame(height: 48)
        if useSettingsStyle {
            row.settingsCard()
        } else {
            row.onboardingCard()
        }
    }

    private var hostCount: String {
        let count = candidate.discoveredHosts.count
        return count == 1 ? "1 host" : "\(count) hosts"
    }
}

private extension View {
    func onboardingCard() -> some View {
        background(.white.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 12)
    }
}
