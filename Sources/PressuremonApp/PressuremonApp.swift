import AppKit
import PressuremonKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private let model = AppModel()

    func applicationDidFinishLaunching(_: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(
            systemSymbolName: "waveform.path.ecg",
            accessibilityDescription: "Pressuremon"
        )
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePopover)
        popover = NSPopover()
        popover.behavior = .transient
        popover.contentSize = NSSize(width: 548, height: 620)
        let controller = NSHostingController(rootView: RootView(model: model))
        if #available(macOS 26.0, *) {
            let glassView = NSGlassEffectView()
            glassView.contentView = controller.view
            popover.contentViewController = NSViewController()
            popover.contentViewController?.view = glassView
        } else {
            let visualEffect = NSVisualEffectView()
            visualEffect.material = .popover
            visualEffect.blendingMode = .behindWindow
            visualEffect.state = .active
            visualEffect.addSubview(controller.view)
            controller.view.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                controller.view.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor),
                controller.view.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor),
                controller.view.topAnchor.constraint(equalTo: visualEffect.topAnchor),
                controller.view.bottomAnchor.constraint(equalTo: visualEffect.bottomAnchor),
            ])
            popover.contentViewController = NSViewController()
            popover.contentViewController?.view = visualEffect
        }
        Task { await model.refresh() }
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.show(
                relativeTo: button.bounds,
                of: button,
                preferredEdge: .minY
            )
        }
    }
}

@main
struct PressuremonApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    var body: some Scene {
        Settings { EmptyView() }
    }
}

struct RootView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Group {
            if model.onboarding {
                OnboardingView(model: model)
            } else {
                PulseStripView(model: model)
            }
        }
        .padding(16)
        .frame(width: 548, height: 620)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.72))
        .task { model.setTimer() }
    }
}
