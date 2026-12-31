import AppKit
import PressuremonKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @State private var isBackHovered = false

    var body: some View {
        VStack(spacing: 0) {
            header
            VStack(alignment: .leading, spacing: 8) {
                if let error = model.lastError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11)).foregroundStyle(Theme.critical)
                        .lineLimit(1).help(error)
                }
                if model.setupState.phase == .manual {
                    ManualConnectView(model: model, showBackButton: false, useSettingsStyle: true)
                } else {
                    serverSection
                    hostsSection
                    appSection
                        .layoutPriority(1)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            SettingsFooter()
        }
        .font(.system(size: 12.5))
        .onExitCommand(perform: handleBack)
    }

    private var header: some View {
        HStack(spacing: 4) {
            Button(action: handleBack) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .frame(width: 26, height: 26)
                    .background(
                        isBackHovered ? Theme.hover : .clear,
                        in: RoundedRectangle(cornerRadius: 6)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isBackHovered = $0 }
            .help("Back").accessibilityLabel("Back")
            .keyboardShortcut(.cancelAction)
            Text(model.setupState.phase == .manual ? "Connect Manually" : "Settings")
                .font(.system(size: 13, weight: .semibold))
            Spacer()
        }
        .padding(.leading, 8).padding(.trailing, 14)
        .frame(height: 42)
        .overlay(alignment: .bottom) { Theme.hairline.frame(height: 1) }
    }

    private var serverSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("NETDATA SERVER")
            HStack(spacing: 10) {
                serverSummary
                Spacer()
                changeServerMenu
            }
            .padding(12)
            .settingsCard()
        }
    }

    @ViewBuilder private var serverSummary: some View {
        if let candidate = model.selectedCandidate {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(candidate.displayTitle).fontWeight(.medium).lineLimit(1)
                    serverStatusCapsule(for: candidate)
                }
                Text(candidate.baseURL.absoluteString)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
        } else {
            Text(isChecking ? "Looking for servers…" : "No Netdata server")
                .fontWeight(.medium).foregroundStyle(Theme.textSecondary)
        }
    }

    private func serverStatusCapsule(for candidate: DiscoveryCandidate) -> some View {
        let count = candidate.discoveredHosts.count
        let isReachable = model.isCandidateReachable(candidate) && count > 0
        let text: String = if isReachable {
            count == 1 ? "1 host" : "\(count) hosts"
        } else if isChecking {
            "Checking…"
        } else {
            "Unreachable"
        }
        return HStack(spacing: 5) {
            Circle().fill(isReachable ? Theme.success : Theme.textMuted).frame(width: 6, height: 6)
            Text(text)
        }
        .font(.system(size: 10.5)).foregroundStyle(Theme.textSecondary)
        .padding(.horizontal, 7).padding(.vertical, 2)
        .background(Theme.hover, in: Capsule())
    }

    private var changeServerMenu: some View {
        Menu {
            if !model.setupState.candidates.isEmpty {
                Picker("Netdata server", selection: Binding(
                    get: { model.preferences.selectedParentURL?.absoluteString },
                    set: { id in
                        guard let id,
                              let candidate = model.setupState.candidates
                              .first(where: { $0.id == id })
                        else { return }
                        model.selectSettingsServer(candidate)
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
            }
            Button("Scan Again") { Task { await model.refresh() } }
                .disabled(isChecking)
            Button("Connect Manually…") {
                model.setupState.phase = .manual
            }
        } label: {
            Text("Change")
        }
        .menuStyle(.button)
        .fixedSize()
    }

    private var hostsSection: some View {
        let candidate = model.selectedCandidate
        let hosts = candidate?.discoveredHosts ?? []
        let includedCount = hosts.filter(isIncluded).count
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                sectionTitle("HOSTS")
                Text("\(includedCount) of \(hosts.count)")
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Theme.hover, in: Capsule())
                Spacer()
                Button("All") {
                    if let candidate {
                        model.selectAllHosts(for: candidate)
                    }
                }
                .disabled(hosts.isEmpty || includedCount == hosts.count)
                Button("None") {
                    if let candidate {
                        model.selectNoHosts(for: candidate)
                    }
                }
                .disabled(includedCount == 0)
            }
            .buttonStyle(.borderless).font(.system(size: 12)).padding(.top, 6)
            ScrollView {
                if hosts.isEmpty {
                    Text(isChecking ? "Checking for hosts…" : "No hosts available")
                        .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                        .frame(maxWidth: .infinity, minHeight: 120)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(hosts.enumerated()), id: \.element.id) { index, host in
                            HostSelectionRow(
                                host: host, isIncluded: isIncluded(host),
                                silhouetteSize: CGSize(width: 32, height: 26),
                                leadingPadding: 12, dividerLeadingInset: 0, detailFontSize: 11.5,
                                showBottomDivider: index < hosts.count - 1, useAccentCheckmark: true
                            ) {
                                model.setHostIncluded(host, !isIncluded(host))
                            }
                        }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxWidth: .infinity, minHeight: 110, maxHeight: .infinity)
            .settingsCard()
        }
    }

    private var appSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("APP")
                .padding(.top, 6)
            VStack(spacing: 0) {
                HStack {
                    Text("Launch at login")
                    Spacer()
                    Toggle("Launch at login", isOn: Binding(
                        get: { model.setupState.launchAtLogin },
                        set: { model.setLaunchAtLogin($0) }
                    ))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small).tint(Theme.action)
                }
                .padding(.horizontal, 12).frame(minHeight: 38)
                Theme.hairline.frame(height: 1)
                NotificationSettingsView(model: model)
                if let updater = model.updater {
                    UpdateSettingsView(updater: updater)
                }
            }
            .settingsCard()
        }
    }

    private var isChecking: Bool {
        model.isRefreshing || !model.setupState.discoveryFinished
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(Theme.textSecondary)
    }

    private func isIncluded(_ host: DiscoveredHost) -> Bool {
        !model.isHidden(id: host.id, nodeName: host.nodeName)
    }

    private func handleBack() {
        if model.setupState.phase == .manual {
            model.backFromManual()
        } else {
            model.closeSettings()
        }
    }
}

private struct SettingsFooter: View {
    var body: some View {
        HStack(spacing: 0) {
            Text("Made with ❤️ in NYC by Eric Litman")
                .font(.system(size: 11)).foregroundStyle(Theme.textMuted)
            Spacer()
            HStack(spacing: 2) {
                ForEach(SocialLink.all) { SocialLinkButton(link: $0) }
            }
        }
        .padding(.leading, 16).padding(.trailing, 9).frame(height: 36)
        .overlay(alignment: .top) { Theme.hairline.frame(height: 1) }
    }
}

private struct SocialLinkButton: View {
    let link: SocialLink
    @State private var isHovered = false

    var body: some View {
        Button {
            NSWorkspace.shared.open(link.url)
        } label: {
            SocialIconShape(pathDescription: link.pathDescription)
                .fill(isHovered ? Theme.textPrimary : Theme.textMuted)
                .frame(width: 13, height: 13)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(link.name)
        .accessibilityLabel(link.name)
    }
}

private struct SocialIconShape: Shape {
    let pathDescription: String

    func path(in rect: CGRect) -> Path {
        guard let raw = Path(pathDescription) else { return Path() }
        let scale = min(rect.width, rect.height) / 24
        return raw.applying(CGAffineTransform(scaleX: scale, y: scale))
    }
}

private struct SocialLink: Identifiable {
    let name: String
    let url: URL
    let pathDescription: String
    var id: String {
        name
    }

    static let all: [SocialLink] = [
        SocialLink(
            name: "GitHub", url: URL(string: "https://github.com/ericlitman/pressuremon")!,
            pathDescription: SocialIconPaths.github
        ),
        SocialLink(
            name: "X", url: URL(string: "https://x.com/ericlitman")!,
            pathDescription: SocialIconPaths.xIcon
        ),
        SocialLink(
            name: "LinkedIn", url: URL(string: "https://linkedin.com/in/ericlitman")!,
            pathDescription: SocialIconPaths.linkedin
        ),
        SocialLink(
            name: "Instagram", url: URL(string: "https://instagram.com/ericlitman")!,
            pathDescription: SocialIconPaths.instagram
        ),
    ]
}

private enum SocialIconPaths {
    static let github = """
    12 0.297 m 5.37 0.297 0 5.67 0 12.297 c 0 17.6 3.438 22.097 8.205 23.682 c 8.805 23.795 \
    9.025 23.424 9.025 23.105 c 9.025 22.82 9.015 22.065 9.01 21.065 c 5.672 21.789 4.968 \
    19.455 4.968 19.455 c 4.422 18.07 3.633 17.7 3.633 17.7 c 2.546 16.956 3.717 16.971 \
    3.717 16.971 c 4.922 17.055 5.555 18.207 5.555 18.207 c 6.625 20.042 8.364 19.512 9.05 \
    19.205 c 9.158 18.429 9.467 17.9 9.81 17.6 c 7.145 17.3 4.344 16.268 4.344 11.67 c \
    4.344 10.36 4.809 9.29 5.579 8.45 c 5.444 8.147 5.039 6.927 5.684 5.274 c 5.684 5.274 \
    6.689 4.952 8.984 6.504 c 9.944 6.237 10.964 6.105 11.984 6.099 c 13.004 6.105 14.024 \
    6.237 14.984 6.504 c 17.264 4.952 18.269 5.274 18.269 5.274 c 18.914 6.927 18.509 8.147 \
    18.389 8.45 c 19.154 9.29 19.619 10.36 19.619 11.67 c 19.619 16.28 16.814 17.295 14.144 \
    17.59 c 14.564 17.95 14.954 18.686 14.954 19.81 c 14.954 21.416 14.939 22.706 14.939 \
    23.096 c 14.939 23.411 15.149 23.786 15.764 23.666 c 20.565 22.092 24 17.592 24 12.297 \
    c 24 5.67 18.627 0.297 12 0.297 c h
    """

    static let xIcon = """
    18.901 1.153 m 22.581 1.153 l 14.541 10.343 l 24 22.846 l 16.594 22.846 l 10.794 15.262 \
    l 4.156 22.846 l 0.474 22.846 l 9.074 13.016 l 0 1.154 l 7.594 1.154 l 12.837 8.086 l h \
    17.61 20.644 m 19.649 20.644 l 6.486 3.24 l 4.298 3.24 l h
    """

    static let linkedin = """
    20.447 20.452 m 16.893 20.452 l 16.893 14.883 l 16.893 13.555 16.866 11.846 15.041 \
    11.846 c 13.188 11.846 12.905 13.291 12.905 14.785 c 12.905 20.452 l 9.351 20.452 l \
    9.351 9 l 12.765 9 l 12.765 10.561 l 12.811 10.561 l 13.288 9.661 14.448 8.711 16.181 \
    8.711 c 19.782 8.711 20.448 11.081 20.448 14.166 c 20.448 20.452 l h 5.337 7.433 m \
    4.193 7.433 3.274 6.507 3.274 5.368 c 3.274 4.23 4.194 3.305 5.337 3.305 c 6.477 3.305 \
    7.401 4.23 7.401 5.368 c 7.401 6.507 6.476 7.433 5.337 7.433 c h 7.119 20.452 m 3.555 \
    20.452 l 3.555 9 l 7.119 9 l 7.119 20.452 l h 22.225 0 m 1.771 0 l 0.792 0 0 0.774 0 \
    1.729 c 0 22.271 l 0 23.227 0.792 24 1.771 24 c 22.222 24 l 23.2 24 24 23.227 24 22.271 \
    c 24 1.729 l 24 0.774 23.2 0 22.222 0 c 22.225 0 l h
    """

    static let instagram = """
    7.03 0.084 m 5.753 0.144 4.881 0.348 4.119 0.647 c 3.33 0.955 2.662 1.367 1.996 2.035 c \
    1.331 2.703 0.921 3.372 0.616 4.162 c 0.321 4.926 0.12 5.799 0.064 7.076 c 0.008 8.354 \
    -0.005 8.764 0.001 12.023 c 0.008 15.282 0.022 15.69 0.084 16.97 c 0.145 18.247 0.348 \
    19.119 0.647 19.881 c 0.955 20.67 1.367 21.338 2.035 22.004 c 2.703 22.669 3.372 23.078 \
    4.164 23.384 c 4.927 23.679 5.8 23.88 7.077 23.936 c 8.355 23.992 8.766 24.005 12.024 \
    23.999 c 15.281 23.992 15.692 23.978 16.971 23.917 c 18.251 23.856 19.118 23.652 19.881 \
    23.354 c 20.67 23.045 21.339 22.634 22.004 21.966 c 22.669 21.298 23.078 20.628 23.383 \
    19.837 c 23.679 19.074 23.88 18.201 23.935 16.925 c 23.991 15.644 24.005 15.235 23.998 \
    11.977 c 23.992 8.719 23.977 8.31 23.917 7.03 c 23.856 5.751 23.653 4.882 23.353 4.119 \
    c 23.045 3.33 22.633 2.662 21.966 1.996 c 21.298 1.33 20.628 0.921 19.838 0.617 c 19.074 \
    0.321 18.202 0.12 16.924 0.065 c 15.647 0.009 15.236 -0.005 11.977 0.001 c 8.718 0.008 \
    8.31 0.021 7.03 0.084 c h 7.17 21.777 m 6 21.726 5.365 21.532 4.942 21.369 c 4.381 \
    21.153 3.982 20.892 3.56 20.474 c 3.138 20.056 2.879 19.655 2.66 19.096 c 2.495 18.673 \
    2.297 18.038 2.243 16.868 c 2.183 15.604 2.171 15.224 2.164 12.02 c 2.157 8.816 2.169 \
    8.437 2.224 7.172 c 2.274 6.003 2.47 5.367 2.632 4.944 c 2.848 4.383 3.109 3.984 3.527 \
    3.562 c 3.946 3.141 4.346 2.881 4.906 2.662 c 5.329 2.497 5.963 2.301 7.133 2.245 c \
    8.398 2.185 8.777 2.173 11.981 2.166 c 15.184 2.159 15.564 2.171 16.83 2.227 c 17.999 \
    2.277 18.635 2.471 19.058 2.635 c 19.619 2.851 20.018 3.11 20.44 3.53 c 20.861 3.949 \
    21.121 4.347 21.34 4.908 c 21.505 5.33 21.702 5.964 21.757 7.135 c 21.817 8.4 21.831 \
    8.78 21.837 11.983 c 21.842 15.186 21.831 15.566 21.776 16.831 c 21.725 18.001 21.531 \
    18.636 21.368 19.06 c 21.152 19.62 20.891 20.02 20.472 20.441 c 20.053 20.863 19.654 \
    21.123 19.094 21.341 c 18.672 21.506 18.036 21.703 16.868 21.759 c 15.602 21.818 15.223 \
    21.831 12.018 21.838 c 8.814 21.845 8.436 21.832 7.17 21.777 c h 16.953 5.586 m 16.954 \
    6.169 17.306 6.693 17.844 6.915 c 18.383 7.137 19.002 7.013 19.413 6.6 c 19.824 6.188 \
    19.946 5.568 19.722 5.03 c 19.498 4.493 18.972 4.143 18.39 4.144 c 17.595 4.146 16.952 \
    4.791 16.953 5.586 c h 5.838 12.012 m 5.845 15.415 8.609 18.168 12.011 18.161 c 15.414 \
    18.155 18.169 15.391 18.162 11.988 c 18.156 8.585 15.391 5.831 11.988 5.838 c 8.585 \
    5.845 5.832 8.609 5.838 12.012 c h 8 12.008 m 7.996 9.799 9.783 8.004 11.992 8 c 14.201 \
    7.995 15.996 9.783 16 11.992 c 16.004 14.201 14.217 15.995 12.008 16 c 10.947 16.002 \
    9.929 15.583 9.177 14.834 c 8.425 14.085 8.002 13.069 8 12.008 c h
    """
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
