import PressuremonKit
import SwiftUI

struct SettingsView: View {
    private enum Tab { case general, t3Sessions }

    @ObservedObject var model: AppModel
    let t3Sessions: T3SessionsModel
    @State private var tab = Tab.general
    @State private var isConnectingManually = false

    var body: some View {
        VStack(spacing: 0) {
            header
            switch tab {
            case .general:
                GeneralSettingsTab(model: model, isConnectingManually: $isConnectingManually)
            case .t3Sessions: T3SettingsTab(t3Sessions: t3Sessions)
            }
            footer
        }
        .font(.system(size: 12.5))
        .onChange(of: model.setupState.manualProbedCandidate) { _, candidate in
            guard let candidate else { return }
            isConnectingManually = false
            model.connectManualCandidate()
            model.startMonitoring(candidate)
        }
    }

    private var header: some View {
        ZStack {
            HStack {
                Text("Settings").font(.system(size: 14, weight: .semibold))
                Spacer()
                Button { model.closeSettings() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Close")
            }
            Picker("Settings", selection: $tab) {
                Text("General").tag(Tab.general)
                Text("T3").tag(Tab.t3Sessions)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        }
        .padding(.horizontal, 16)
        .frame(height: 46)
        .overlay(alignment: .bottom) { Theme.hairline.frame(height: 1) }
    }

    private var footer: some View {
        HStack {
            if tab == .general, let error = model.lastError {
                SettingsNotice(text: error)
            }
            Spacer()
            Button("Done") { model.closeSettings() }
                .buttonStyle(.borderedProminent).tint(Theme.action)
        }
        .padding(.horizontal, 16)
        .frame(height: 48)
        .overlay(alignment: .top) { Theme.hairline.frame(height: 1) }
    }
}

private struct GeneralSettingsTab: View {
    @ObservedObject var model: AppModel
    @Binding var isConnectingManually: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingsSectionTitle("NETDATA SERVER")
            serverCard
            hostsHeader
            hostList
            SettingsSectionTitle("APP").padding(.top, 6)
            SettingsToggleRow(title: "Launch at login", isOn: Binding(
                get: { model.setupState.launchAtLogin },
                set: { model.setLaunchAtLogin($0) }
            ))
            .settingsCard()
        }
        .padding(16)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var serverCard: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(model.monitoredServer?.displayTitle ?? "Not connected")
                            .fontWeight(.medium)
                        if !hosts.isEmpty {
                            HStack(spacing: 5) {
                                StatusDot(color: Theme.success)
                                Text(hosts.count == 1 ? "1 host" : "\(hosts.count) hosts")
                            }
                            .settingsCapsule()
                        }
                    }
                    if let url = model.monitoredServer?.baseURL {
                        Text(verbatim: url.absoluteString)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
                .lineLimit(1)
                Spacer()
                changeMenu
            }
            .padding(12)
            if isConnectingManually {
                Theme.hairline.frame(height: 1)
                manualRow
            }
        }
        .settingsCard()
    }

    private var changeMenu: some View {
        Menu("Change") {
            Picker("Netdata server", selection: Binding(
                get: { model.monitoredServer?.id },
                set: { id in
                    guard let candidate = model.setupState.candidates.first(where: {
                        $0.id == id
                    }) else { return }
                    model.startMonitoring(candidate)
                }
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
            Button("Connect Manually…") { isConnectingManually = true }
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .fixedSize()
    }

    private var manualRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                TextField("Address", text: $model.setupState.manualURL,
                          prompt: Text(verbatim: "studio2:19999").foregroundStyle(Theme.textMuted))
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5, design: .monospaced))
                    .autocorrectionDisabled()
                    .onSubmit { model.probeManualServer() }
                    .onChange(of: model.setupState.manualURL) { model.clearManualProbe() }
                Button("Connect") { model.probeManualServer() }
                    .buttonStyle(.bordered)
                    .disabled(
                        model.setupState.manualURL.isEmpty || model.setupState.isProbingManual
                    )
            }
            if let error = model.setupState.manualError {
                SettingsNotice(text: error)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private var hostsHeader: some View {
        HStack(spacing: 8) {
            SettingsSectionTitle("HOSTS")
            Text("\(includedCount) of \(hosts.count)").monospacedDigit().settingsCapsule()
            Spacer()
            Button("All") { model.setHosts(hosts, included: true) }
                .disabled(includedCount == hosts.count)
            Button("None") { model.setHosts(hosts, included: false) }
                .disabled(includedCount == 0)
        }
        .buttonStyle(.borderless)
        .padding(.top, 6)
    }

    private var hostList: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(hosts) { host in
                    if host.id != hosts.first?.id {
                        Theme.hairline.frame(height: 1).padding(.leading, 54)
                    }
                    SettingsHostRow(host: host, isIncluded: isIncluded(host)) {
                        model.setHostIncluded(host, !isIncluded(host))
                    }
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: .infinity)
        .settingsCard()
    }

    private var hosts: [DiscoveredHost] {
        model.monitoredHosts
    }

    private var includedCount: Int {
        hosts.filter(isIncluded).count
    }

    private func isIncluded(_ host: DiscoveredHost) -> Bool {
        !model.isHidden(id: host.id, nodeName: host.nodeName)
    }
}

private struct SettingsHostRow: View {
    let host: DiscoveredHost
    let isIncluded: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                HardwareSilhouetteView(host: host, size: CGSize(width: 32, height: 26))
                Text(host.nodeName).fontWeight(.medium)
                Spacer()
                Text(HardwareIdentity(host).displayName)
                    .font(.system(size: 11.5)).foregroundStyle(Theme.textSecondary)
                Image(systemName: isIncluded ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(isIncluded ? Theme.action : Theme.textMuted)
            }
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(height: 38)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isIncluded ? .isSelected : [])
    }
}

struct SettingsSectionTitle: View {
    private let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(Theme.textSecondary)
    }
}

struct SettingsToggleRow: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(Theme.action)
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
    }
}

struct SettingsNotice: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.system(size: 11))
            .foregroundStyle(Theme.warning)
            .lineLimit(2)
            .help(text)
    }
}

struct StatusDot: View {
    let color: Color

    var body: some View {
        Circle().fill(color).frame(width: 6, height: 6)
    }
}

extension View {
    func settingsCard() -> some View {
        background(Theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline) }
    }

    func settingsCapsule() -> some View {
        font(.system(size: 10.5))
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(Theme.hover, in: Capsule())
            .fixedSize()
    }
}
