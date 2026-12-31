import SwiftUI

struct UpdateSettingsView: View {
    @ObservedObject var updater: UpdaterController

    var body: some View {
        Theme.hairline.frame(height: 1)
        HStack {
            Text("Automatic updates")
            Spacer()
            Toggle("Automatic updates", isOn: $updater.automaticallyChecksForUpdates)
                .labelsHidden().toggleStyle(.switch).controlSize(.small).tint(Theme.action)
        }
        .padding(.horizontal, 12).frame(minHeight: 38)
        Theme.hairline.frame(height: 1)
        HStack(spacing: 8) {
            Text("Updates")
            if !updater.installedVersion.isEmpty {
                Text(updater.installedVersion)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            Button("Check for Updates…") { updater.checkForUpdates() }
                .controlSize(.small).disabled(!updater.canCheckForUpdates)
        }
        .padding(.horizontal, 12).frame(minHeight: 38)
    }
}
