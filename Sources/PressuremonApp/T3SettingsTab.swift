import PressuremonKit
import SwiftUI

struct T3SettingsTab: View {
    @ObservedObject var t3Sessions: T3SessionsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingsSectionTitle("PANEL")
            SettingsToggleRow(title: "Show T3 Sessions column", isOn: Binding(
                get: { t3Sessions.showsColumn },
                set: { t3Sessions.setShowsColumn($0) }
            ))
            .settingsCard()
            SettingsSectionTitle("LOCAL T3").padding(.top, 6)
            localCard
            SettingsSectionTitle("REMOTE WORKFLOW HOSTS").padding(.top, 6)
            remoteCard
        }
        .padding(16)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var localCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let server = t3Sessions.servers.first(where: { $0.kind == .local }) {
                connectedLocalRow(server)
            } else {
                disconnectedLocalRow
            }
            notice(for: .local)
        }
        .settingsCard()
    }

    private func connectedLocalRow(_ server: T3SavedServer) -> some View {
        let reading = t3Sessions.reading(of: server)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                ServerStatus(
                    title: reading?.failure == nil ? "Connected" : server.label,
                    failure: reading?.failure
                )
                Text(verbatim: server.endpointURL.absoluteString)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.textSecondary)
                HStack(spacing: 6) {
                    Text(T3OAuth.scope).monospaced().settingsCapsule()
                    if let reading, reading.failure == nil {
                        let count = reading.environments.count - 1
                        Text(count == 1 ? "1 linked host" : "\(count) linked hosts")
                            .settingsCapsule()
                    }
                }
            }
            .lineLimit(1)
            Spacer()
            Button("Disconnect") { t3Sessions.disconnect(server) }.buttonStyle(.bordered)
        }
        .padding(12)
    }

    private var disconnectedLocalRow: some View {
        HStack(spacing: 10) {
            switch t3Sessions.localDiscovery {
            case .searching: ProgressView().controlSize(.small)
            case .found: Text("Not connected")
            case let .missing(reason): Text(reason).foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            if t3Sessions.connecting == .local {
                Button("Cancel") { t3Sessions.cancelConnection() }.buttonStyle(.bordered)
            } else {
                Button("Copy Code & Open T3") { t3Sessions.connectLocal() }
                    .buttonStyle(.borderedProminent).tint(Theme.action)
                    .disabled(!canConnectLocal)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 48)
    }

    private var canConnectLocal: Bool {
        if case .found = t3Sessions.localDiscovery {
            return t3Sessions.connecting == nil
        }
        return false
    }

    private var remoteCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            let remotes = t3Sessions.servers.filter { $0.kind == .remote }
            if !remotes.isEmpty {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(remotes) { server in
                            if server.id != remotes.first?.id {
                                Theme.hairline.frame(height: 1).padding(.leading, 12)
                            }
                            remoteRow(server)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: CGFloat(remotes.count) * 48)
                Theme.hairline.frame(height: 1)
            }
            addRow
            notice(for: .remote)
        }
        .settingsCard()
    }

    private func remoteRow(_ server: T3SavedServer) -> some View {
        let reading = t3Sessions.reading(of: server)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    ServerStatus(title: server.label, failure: reading?.failure)
                    if let reading, reading.failure == nil, reading.workflows != nil {
                        Text("Workflows").settingsCapsule()
                    }
                }
                Text(verbatim: address(of: server.endpointURL))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.textSecondary)
            }
            .lineLimit(1)
            Spacer()
            Button("Disconnect") { t3Sessions.disconnect(server) }.buttonStyle(.bordered)
        }
        .padding(.horizontal, 12)
        .frame(height: 48)
    }

    private var addRow: some View {
        HStack(spacing: 10) {
            TextField("T3 address", text: $t3Sessions.remoteAddress,
                      prompt: Text(verbatim: "https://host.ts.net:9449/mcp")
                          .foregroundStyle(Theme.textMuted))
                .textFieldStyle(.plain)
                .font(.system(size: 11.5, design: .monospaced))
                .autocorrectionDisabled()
                .onSubmit { t3Sessions.connectRemote() }
                .disabled(t3Sessions.connecting == .remote)
            if t3Sessions.connecting == .remote {
                Button("Cancel") { t3Sessions.cancelConnection() }.buttonStyle(.bordered)
            } else {
                Button("Connect") { t3Sessions.connectRemote() }
                    .buttonStyle(.bordered)
                    .disabled(t3Sessions.remoteAddress.isEmpty || t3Sessions.connecting != nil)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
    }

    @ViewBuilder private func notice(for kind: T3ServerKind) -> some View {
        if let text = t3Sessions.notices[kind] {
            SettingsNotice(text: text).padding(.horizontal, 12).padding(.bottom, 10)
        }
    }

    private func address(of url: URL) -> String {
        [url.host, url.port.map(String.init)].compactMap(\.self).joined(separator: ":")
    }
}

private struct ServerStatus: View {
    let title: String
    let failure: T3Error?

    var body: some View {
        HStack(spacing: 6) {
            StatusDot(color: failure == nil ? Theme.success : Theme.warning)
            Text(title).fontWeight(.medium)
            if let failure {
                Text(failure.localizedDescription)
                    .font(.system(size: 11)).foregroundStyle(Theme.warning)
                    .help(failure.localizedDescription)
            }
        }
    }
}
