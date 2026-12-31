import AppKit
import Combine
import PressuremonKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var sizeObserver: AnyCancellable?
    private var globalClickMonitor: Any?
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
        popover.behavior = .applicationDefined
        popover.delegate = self
        popover.appearance = NSAppearance(named: .darkAqua)
        let controller = NSHostingController(rootView: RootView(model: model))
        controller.sizingOptions = []
        popover.contentViewController = controller
        popover.contentSize = Self.clampedSize(
            Self.popoverSize(onboarding: model.onboarding, phase: model.setupState.phase)
        )
        sizeObserver = model.$onboarding
            .combineLatest(model.$setupState.map(\.phase))
            .map(Self.popoverSize)
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [popover] size in
                popover?.contentSize = Self.clampedSize(size)
            }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleResignActive),
            name: NSApplication.didResignActiveNotification,
            object: NSApp
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleBecomeActive),
            name: NSApplication.didBecomeActiveNotification,
            object: NSApp
        )
        model.notificationClient.onMuteAction = { [model] key, hostName in
            model.muteNotification(hostID: key.hostID, metric: key.metric, hostName: hostName)
        }
        model.notificationClient.onOpenHost = { [weak self] hostID in
            self?.openHostFromNotification(hostID)
        }
        model.setTimer()
        Task {
            await model.refreshNotificationAuthorization()
            await model.refresh()
        }
    }

    func applicationWillTerminate(_: Notification) {
        removeGlobalClickMonitor()
    }

    func popoverDidShow(_: Notification) {
        installGlobalClickMonitor()
        model.handlePopoverOpened()
    }

    func popoverDidClose(_: Notification) {
        removeGlobalClickMonitor()
        model.handlePopoverClosed()
    }

    private static func popoverSize(onboarding: Bool, phase: OnboardingState.Phase) -> NSSize {
        onboarding ? onboardingSize(for: phase) : NSSize(width: 580, height: 588)
    }

    private static func clampedSize(_ size: NSSize) -> NSSize {
        let available = NSScreen.main?.visibleFrame.height ?? size.height
        return NSSize(width: size.width, height: min(size.height, available))
    }

    private static func onboardingSize(for phase: OnboardingState.Phase) -> NSSize {
        switch phase {
        case .discovering: NSSize(width: 468, height: 320)
        case .ready: NSSize(width: 468, height: 576)
        case .manual: NSSize(width: 468, height: 330)
        }
    }

    @objc private func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            showPopover()
        }
    }

    private func showPopover() {
        guard let button = statusItem.button else { return }
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    private func openHostFromNotification(_ hostID: String) {
        if model.showingSettings {
            model.closeSettings()
        }
        if model.onboarding, model.preferences.onboardingComplete {
            model.closeOnboarding()
        }
        model.expandHost(hostID)
        showPopover()
    }

    @objc private func handleBecomeActive() {
        Task { await model.refreshNotificationAuthorization() }
    }

    @objc private func handleResignActive() {
        closePopoverIfShown()
    }

    private func closePopoverIfShown() {
        if popover.isShown {
            popover.performClose(nil)
        }
    }

    private func installGlobalClickMonitor() {
        removeGlobalClickMonitor()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            Task { @MainActor in
                self?.closePopoverIfShown()
            }
        }
    }

    private func removeGlobalClickMonitor() {
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
            globalClickMonitor = nil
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
            } else if model.showingSettings {
                SettingsView(model: model)
            } else {
                PulseStripView(model: model)
            }
        }
        .foregroundStyle(Theme.textPrimary)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background((model.onboarding ? Theme.onboardingCanvas : Theme.canvas).ignoresSafeArea())
        .preferredColorScheme(.dark)
    }
}
