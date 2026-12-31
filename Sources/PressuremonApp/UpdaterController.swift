import AppKit
import PressuremonKit
@preconcurrency import Sparkle

@MainActor
final class UpdaterController: NSObject, ObservableObject, SPUStandardUserDriverDelegate {
    @Published private(set) var canCheckForUpdates = false
    @Published var automaticallyChecksForUpdates = false {
        didSet {
            let updater = controller.updater
            if updater.automaticallyChecksForUpdates != automaticallyChecksForUpdates {
                updater.automaticallyChecksForUpdates = automaticallyChecksForUpdates
            }
        }
    }

    let installedVersion: String
    private let onWillPresentUI: @MainActor () -> Void
    private var controller: SPUStandardUpdaterController!
    private var observations: [NSKeyValueObservation] = []

    static func make(
        bundle: Bundle = .main, onWillPresentUI: @escaping @MainActor () -> Void
    ) -> UpdaterController? {
        guard UpdatePolicy.isConfigured(
            isBundledApp: bundle.bundleURL.pathExtension == "app",
            feedURL: bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String,
            publicEDKey: bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
            requireHTTPS: false
        ) else { return nil }
        return UpdaterController(bundle: bundle, onWillPresentUI: onWillPresentUI)
    }

    private init(bundle: Bundle, onWillPresentUI: @escaping @MainActor () -> Void) {
        installedVersion = UpdatePolicy.formattedVersion(
            shortVersion: bundle
                .object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            buildVersion: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        )
        self.onWillPresentUI = onWillPresentUI
        super.init()
        controller = SPUStandardUpdaterController(
            startingUpdater: false, updaterDelegate: nil, userDriverDelegate: self
        )
        observeUpdater()
    }

    func start() {
        controller.startUpdater()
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
