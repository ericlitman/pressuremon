import PressuremonKit
import SwiftUI

struct OnboardingView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Pressuremon")
                    .font(.title2.weight(.semibold)); Spacer(); Button { model.closeOnboarding()
                    } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
            }
            if let error = model.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.red)
            }
            switch model.setupState.phase {
            case .discovering:
                VStack(alignment: .leading, spacing: 12) {
                    ProgressView(); Text("Discovering Netdata parents…")
                        .font(.headline); Text("Checking this Mac and reachable Tailscale peers")
                        .font(.caption).foregroundStyle(.secondary)
                }
            case .ready:
                ready
            case .manual:
                manual
            }
        }
    }

    private var ready: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Your fleet is ready").font(.title3.weight(.semibold))
            if let candidate = model.setupState.candidates.first {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Image(systemName: "server.rack"); Text(candidate.baseURL.absoluteString)
                            .font(.callout.weight(.semibold)); Spacer(); Text(candidate
                                .isParent ? "Parent" : "Agent")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text("\(candidate.reachableHostCount) hosts discovered").font(.caption)
                        .foregroundStyle(.secondary)
                    hostSelection(for: candidate)
                    Button("Start Monitoring") { model.startMonitoring(candidate) }
                        .buttonStyle(.borderedProminent).frame(maxWidth: .infinity)
                }
                .padding(14).background(.quaternary.opacity(0.45))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            Toggle(
                "Launch at login",
                isOn: Binding(
                    get: { model.setupState.launchAtLogin },
                    set: { model.setLaunchAtLogin($0) }
                )
            )
            Button("Connect to another server…") { model.setupState.phase = .manual }
                .buttonStyle(.link)
        }
    }

    private func hostSelection(for candidate: DiscoveryCandidate) -> some View {
        let hosts = candidate.hosts.sorted()
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 5) {
                ForEach(hosts, id: \.self) { host in
                    Toggle(host, isOn: Binding(
                        get: { !model.hiddenHostIDs.contains(host) },
                        set: { model.setHostIncluded(host, $0) }
                    ))
                    .toggleStyle(.checkbox)
                }
            }
        }
        .frame(maxHeight: 180)
    }

    private var manual: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Manual server").font(.title3.weight(.semibold))
            TextField("http://host:19999", text: $model.setupState.manualURL)
                .textFieldStyle(.roundedBorder)
            if let error = model.setupState
                .manualError
            {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            HStack {
                if !model.setupState.candidates.isEmpty {
                    Button("Back") {
                        model.cancelManualConnection(); model.setupState.phase = .ready
                    }
                    .buttonStyle(.link)
                }
                Spacer(); Button("Connect") { model.connectManual() }
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}
