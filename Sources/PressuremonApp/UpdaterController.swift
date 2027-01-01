import AppKit
import PressuremonKit
@preconcurrency import Sparkle

@MainActor
final class UpdaterController: NSObject, ObservableObject, SPUStandardUserDriverDelegate,
    SPUUpdaterDelegate
{
    @Published private(set) var canCheckForUpdates = false
    @Published var automaticallyChecksForUpdates = false {
        didSet {
            let updater = controller.updater
            if updater.automaticallyChecksForUpdates != automaticallyChecksForUpdates {
                updater.automaticallyChecksForUpdates = automaticallyChecksForUpdates
                if automaticallyChecksForUpdates {
                    updater.automaticallyDownloadsUpdates = true
                }
            }
        }
    }

    let installedVersion: String
    private let onWillPresentUI: @MainActor () -> Void
    private weak var popover: NSPopover?
    private var pendingInstallation: (() -> Void)?
    private var controller: SPUStandardUpdaterController!
    private var observations: [NSKeyValueObservation] = []

    static func make(
        bundle: Bundle = .main, onWillPresentUI: @escaping @MainActor () -> Void
    ) -> UpdaterController? {
        guard UpdatePolicy.isConfigured(bundle: bundle) else { return nil }
        return UpdaterController(bundle: bundle, onWillPresentUI: onWillPresentUI)
    }

    private init(bundle: Bundle, onWillPresentUI: @escaping @MainActor () -> Void) {
        installedVersion = bundle
            .object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        self.onWillPresentUI = onWillPresentUI
        super.init()
        controller = SPUStandardUpdaterController(
            startingUpdater: false, updaterDelegate: self, userDriverDelegate: self
        )
        observeUpdater()
    }

    func start(popover: NSPopover) {
        self.popover = popover
        controller.startUpdater()
    }

    func updater(
        _: SPUUpdater, willInstallUpdateOnQuit _: SUAppcastItem,
        immediateInstallationBlock install: @escaping () -> Void
    ) -> Bool {
        pendingInstallation = install
        installPendingUpdateIfReady()
        return true
    }

    func installPendingUpdateIfReady() {
        guard let pendingInstallation, popover?.isShown != true else { return }
        self.pendingInstallation = nil
        if automaticallyChecksForUpdates {
            pendingInstallation()
        }
    }

    func checkForUpdates() {
        guard canCheckForUpdates else { return }
        bringToForeground()
        controller.checkForUpdates(nil)
    }

    func standardUserDriverWillShowModalAlert() {
        bringToForeground()
    }

    func standardUserDriverWillHandleShowingUpdate(
        _: Bool, forUpdate _: SUAppcastItem, state _: SPUUserUpdateState
    ) {
        bringToForeground()
        // Sparkle orders a scheduled alert behind other windows; a second check focuses it.
        DispatchQueue.main.async { [controller] in controller?.checkForUpdates(nil) }
    }

    private func bringToForeground() {
        onWillPresentUI()
        NSApp.activate(ignoringOtherApps: true)
    }

    private func observeUpdater() {
        let updater = controller.updater
        observations = [
            updater.observe(\.canCheckForUpdates, options: .initial) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.syncFromUpdater() }
            },
            updater.observe(
                \.automaticallyChecksForUpdates, options: .initial
            ) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.syncFromUpdater() }
            },
        ]
    }

    private func syncFromUpdater() {
        let updater = controller.updater
        canCheckForUpdates = updater.canCheckForUpdates
        if automaticallyChecksForUpdates != updater.automaticallyChecksForUpdates {
            automaticallyChecksForUpdates = updater.automaticallyChecksForUpdates
        }
    }
}
