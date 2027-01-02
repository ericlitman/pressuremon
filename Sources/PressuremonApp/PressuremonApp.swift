import AppKit
import Combine
import PressuremonKit
import ServiceManagement
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var sizeObserver: AnyCancellable?
    private var globalClickMonitor: Any?
    private var model: AppModel!

    override init() {
        super.init()
        model = AppModel(
            loginService: SMAppService.mainApp,
            updater: UpdaterController.make { [weak self] in
                self?.closePopoverIfShown()
            }
        )
    }

    func applicationDidFinishLaunching(_: Notification) {
        model.t3Sessions.discoverLocal()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = Self.statusBarIcon()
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
            Self.popoverSize(
                onboarding: model.onboarding, phase: model.setupState.phase,
                drawsColumn: model.t3Sessions.drawsColumn
            )
        )
        sizeObserver = model.$onboarding
            .combineLatest(model.$setupState.map(\.phase), model.t3Sessions.$drawsColumn)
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
        model.notificationClient.onMuteAction = { [weak self] key, hostName in
            self?.model.muteNotification(hostID: key.hostID, metric: key.metric, hostName: hostName)
        }
        model.notificationClient.onOpenHost = { [weak self] hostID in
            self?.openHostFromNotification(hostID)
        }
        model.setTimer()
        model.updater?.start(popover: popover)
        model.refreshNotificationAuthorization()
        Task { await model.refresh() }
    }

    func applicationWillTerminate(_: Notification) {
        removeGlobalClickMonitor()
    }

    func popoverDidShow(_: Notification) {
        installGlobalClickMonitor()
        model.t3Sessions.handlePopoverOpened()
        model.handlePopoverOpened()
    }

    func popoverDidClose(_: Notification) {
        removeGlobalClickMonitor()
        model.t3Sessions.handlePopoverClosed()
        model.handlePopoverClosed()
        model.updater?.installPendingUpdateIfReady()
    }

    static func statusBarIcon() -> NSImage {
        let size = NSSize(width: 16, height: 16)
        let names = ["pressure_mon_menubar_16", "pressure_mon_menubar_16@2x"]
        guard let bundle = resourceBundle() else {
            preconditionFailure("Missing Pressuremon menu bar icon resources")
        }
        let image = NSImage(size: size)
        for name in names {
            guard let url = bundle.url(forResource: name, withExtension: "png"),
                  let data = try? Data(contentsOf: url),
                  let rep = NSBitmapImageRep(data: data)
            else {
                preconditionFailure("Missing Pressuremon menu bar icon resources")
            }
            rep.size = size
            image.addRepresentation(rep)
        }
        image.isTemplate = false
        image.accessibilityDescription = "Pressuremon"
        return image
    }

    private static func resourceBundle() -> Bundle? {
        let codeBundle = Bundle(for: AppDelegate.self)
        let directories = [
            Bundle.main.resourceURL,
            Bundle.main.bundleURL,
            codeBundle.resourceURL,
            codeBundle.bundleURL.deletingLastPathComponent(),
        ]
        for case let directory? in directories {
            let bundleURL = directory.appendingPathComponent("pressuremon_PressuremonApp.bundle")
            if let bundle = Bundle(url: bundleURL) {
                return bundle
            }
        }
        return nil
    }

    private static func popoverSize(
        onboarding: Bool, phase: OnboardingState.Phase, drawsColumn: Bool
    ) -> NSSize {
        onboarding ? onboardingSize(for: phase) : NSSize(
            width: drawsColumn ? 670 : 580,
            height: 588
        )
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

    func openSettings() {
        if !model.showingSettings {
            model.openSettings()
        }
        if !popover.isShown {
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
        model.refreshNotificationAuthorization()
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
            .restorationBehavior(.disabled)
            .commands {
                CommandGroup(replacing: .appSettings) {
                    Button("Settings…") { delegate.openSettings() }
                        .keyboardShortcut(",")
                }
            }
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
                PulseStripView(model: model, t3Sessions: model.t3Sessions)
            }
        }
        .foregroundStyle(Theme.textPrimary)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background((model.onboarding ? Theme.onboardingCanvas : Theme.canvas).ignoresSafeArea())
        .preferredColorScheme(.dark)
    }
}
