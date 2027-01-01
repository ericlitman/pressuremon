import PressuremonKit
import SwiftUI
import SystemConfiguration

struct T3SettingsRow: View {
    @ObservedObject var t3Sessions: T3SessionsModel
    let open: () -> Void

    var body: some View {
        let count = t3Sessions.servers.count
        let status = count == 0 ? "Not connected" : "\(count) connected"
        return Button(action: open) {
            HStack {
                Text("T3 sessions")
                Spacer()
                Text(status)
                    .foregroundStyle(Theme.textSecondary)
                Image(systemName: "chevron.right").foregroundStyle(Theme.textSecondary)
            }
            .padding(.horizontal, 12).frame(height: 38)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct T3SettingsView: View {
    @ObservedObject var t3Sessions: T3SessionsModel
    let back: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                settingsToggle("Show in panel", isOn: Binding(
                    get: { t3Sessions.showsColumn }, set: t3Sessions.setShowsColumn
                ))
                .settingsCard()
                sectionTitle("THIS MAC").padding(.top, 6)
                VStack(alignment: .leading, spacing: 0) {
                    if let server = t3Sessions.servers.first(where: { $0.kind == .local }) {
                        serverRow(server)
                    } else {
                        localConnect
                    }
                    notice(t3Sessions.notices[.local])
                }
                .settingsCard()
                sectionTitle("WORKFLOW HOSTS").padding(.top, 6)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(t3Sessions.servers.filter { $0.kind == .remote }) { server in
                        serverRow(server)
                        Theme.hairline.frame(height: 1)
                    }
                    remoteConnect
                    notice(t3Sessions.notices[.remote])
                }
                .settingsCard()
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .onAppear { t3Sessions.discoverLocal() }
    }

    private var hostName: String {
        SCDynamicStoreCopyLocalHostName(nil) as String? ?? ProcessInfo.processInfo.hostName
    }

    private var localConnect: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(hostName).fontWeight(.medium)
                if t3Sessions.discoveryStatus != t3Sessions.notices[.local] {
                    Text(t3Sessions.discoveryStatus).foregroundStyle(Theme.textSecondary)
                }
            }
            Spacer()
            if t3Sessions.connecting == .local {
                Button("Cancel", action: t3Sessions.cancelConnection)
            } else {
                Button("Copy Code & Open T3", action: t3Sessions.connectLocal)
                    .buttonStyle(.borderedProminent).tint(Theme.action)
                    .disabled(t3Sessions.connecting != nil)
            }
        }
        .padding(12)
    }

    private var remoteConnect: some View {
        HStack(spacing: 14) {
            Text("Address").foregroundStyle(Theme.textSecondary)
            TextField(
                "T3 address", text: $t3Sessions.remoteAddress,
                prompt: Text(verbatim: "https://host.ts.net:9449")
                    .foregroundStyle(Theme.textMuted)
            )
            .textFieldStyle(.plain)
            .autocorrectionDisabled()
            .onSubmit(t3Sessions.connectRemote)
            .onExitCommand(perform: back)
            .disabled(t3Sessions.connecting != nil)
            if t3Sessions.connecting == .remote {
                Button("Cancel", action: t3Sessions.cancelConnection)
            } else {
                Button("Connect", action: t3Sessions.connectRemote)
                    .disabled(t3Sessions.remoteAddress.isEmpty || t3Sessions.connecting != nil)
            }
        }
        .buttonStyle(.bordered)
        .padding(.horizontal, 14)
        .frame(height: 40)
    }

    @ViewBuilder private func serverRow(_ server: T3SavedServer) -> some View {
        let local = server.kind == .local
        let poll = t3Sessions.poll(for: server)
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(local ? hostName : server.label).fontWeight(.medium).lineLimit(1)
                    if local, let count = poll?.linkedCount {
                        statusCapsule(
                            count == 1 ? "1 linked host" : "\(count) linked hosts",
                            isReachable: poll?.failure == nil
                        )
                    }
                }
                Text(address(for: server))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            Spacer()
            Button("Disconnect") { t3Sessions.disconnect(server) }
        }
        .padding(12)
        notice(poll?.failure?.localizedDescription)
    }

    private func address(for server: T3SavedServer) -> String {
        if server.kind == .local {
            guard let local = t3Sessions.localServer else { return t3Sessions.discoveryStatus }
            guard local.environmentID == server.environmentID else {
                return T3Error.mismatch.localizedDescription
            }
            return local.endpointURL.absoluteString
        }
        let url = server.endpointURL
        return "\(url.host ?? server.label):\(url.port ?? 443)"
    }

    @ViewBuilder private func notice(_ text: String?) -> some View {
        if let text {
            Text(text).font(.system(size: 11)).foregroundStyle(Theme.critical)
                .padding(.horizontal, 12).padding(.bottom, 10)
        }
    }
}
