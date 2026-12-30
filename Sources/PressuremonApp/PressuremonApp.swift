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
        let controller = NSHostingController(rootView: RootView(
            model: model,
            t3Sessions: model.t3Sessions
        ))
        controller.sizingOptions = []
        popover.contentViewController = controller
        sizeObserver = model.$onboarding
            .combineLatest(
                model.$setupState.map(\.phase), model.$showingSettings,
                model.t3Sessions.$showsColumn
            )
            .map { onboarding, phase, showingSettings, showsColumn in
                if onboarding {
                    Self.onboardingSize(for: phase)
                } else if showingSettings {
                    NSSize(width: 468, height: 520)
                } else {
                    NSSize(width: showsColumn ? 670 : 580, height: 588)
                }
            }
            .removeDuplicates()
            .sink { [popover] size in
                let available = NSScreen.main?.visibleFrame.height ?? size.height
                popover?.contentSize = NSSize(
                    width: size.width, height: min(size.height, available)
                )
            }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleResignActive),
            name: NSApplication.didResignActiveNotification,
            object: NSApp
        )
        model.setTimer()
        Task { await model.refresh() }
    }

    func applicationWillTerminate(_: Notification) {
        removeGlobalClickMonitor()
    }

    func popoverDidShow(_: Notification) {
        installGlobalClickMonitor()
        model.handlePopoverOpened()
        model.t3Sessions.handlePopoverOpened()
    }

    func popoverDidClose(_: Notification) {
        removeGlobalClickMonitor()
        model.handlePopoverClosed()
        model.t3Sessions.handlePopoverClosed()
    }

    private static func onboardingSize(for phase: OnboardingState.Phase) -> NSSize {
        switch phase {
        case .discovering: NSSize(width: 468, height: 320)
        case .ready: NSSize(width: 468, height: 576)
        case .manual: NSSize(width: 468, height: 330)
        }
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            NSApp.activate()
            popover.show(
                relativeTo: button.bounds,
                of: button,
                preferredEdge: .minY
            )
            popover.contentViewController?.view.window?.makeKey()
        }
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
    let t3Sessions: T3SessionsModel
    var body: some View {
        Group {
            if model.onboarding {
                OnboardingView(model: model)
            } else if model.showingSettings {
                SettingsView(model: model, t3Sessions: t3Sessions)
            } else {
                PulseStripView(model: model, t3Sessions: t3Sessions)
            }
        }
        .foregroundStyle(Theme.textPrimary)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background((model.onboarding ? Theme.onboardingCanvas : Theme.canvas).ignoresSafeArea())
        .preferredColorScheme(.dark)
    }
}
