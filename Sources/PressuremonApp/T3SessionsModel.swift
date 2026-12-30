import AppKit
import PressuremonKit
import SwiftUI

@MainActor
final class T3SessionsModel: ObservableObject {
    enum LocalDiscovery {
        case searching
        case found(T3LocalServer)
        case missing(String)
    }

    @Published private(set) var servers: [T3SavedServer]
    @Published private(set) var showsColumn: Bool
    @Published private(set) var snapshot = T3FleetSnapshot()
    @Published private(set) var localDiscovery = LocalDiscovery.searching
    @Published private(set) var connecting: T3ServerKind?
    @Published private(set) var notices: [T3ServerKind: String] = [:]
    @Published var remoteAddress = ""
    private let preferences: PreferencesStore
    private let keychain = T3KeychainStore()
    private let collector = T3FleetCollector()
    private var popoverIsOpen = false
    private var polling: Task<Void, Never>?
    private var discovering: Task<Void, Never>?
    private var connection: Task<Void, Never>?

    init(preferences: PreferencesStore) {
        self.preferences = preferences
        servers = preferences.t3Servers
        showsColumn = preferences.showT3SessionsColumn
    }

    func reading(of server: T3SavedServer) -> T3ServerReading? {
        snapshot.servers.first { $0.serverID == server.id }
    }

    func handlePopoverOpened() {
        popoverIsOpen = true
        updatePolling()
    }

    func handlePopoverClosed() {
        popoverIsOpen = false
        updatePolling()
    }

    func setShowsColumn(_ shows: Bool) {
        showsColumn = shows
        preferences.showT3SessionsColumn = shows
        updatePolling()
    }

    func updatePolling() {
        polling?.cancel()
        polling = nil
        guard popoverIsOpen, showsColumn, !servers.isEmpty else { return }
        polling = Task {
            while !Task.isCancelled {
                let started = ContinuousClock.now
                if let updated = try? await collector.collect(servers), !Task.isCancelled {
                    snapshot = updated
                }
                try? await Task.sleep(until: started + .seconds(15), clock: .continuous)
            }
        }
    }

    func discoverLocal() {
        discovering?.cancel()
        discovering = Task {
            do {
                let found = try await T3Discovery.discover()
                guard !Task.isCancelled else { return }
                localDiscovery = .found(found)
            } catch {
                guard !Task.isCancelled else { return }
                localDiscovery = .missing((error as? T3Error ?? .unreachable).localizedDescription)
            }
        }
    }
}

extension T3SessionsModel {
    func connectLocal() {
        guard case let .found(local) = localDiscovery else { return }
        connect(.local) { [self] in
            let code = try await T3Discovery.createPairingCode(
                ttl: "2m", label: "Pressuremon", scope: T3OAuth.scope
            )
            try Task.checkCancellation()
            let change = copy(code)
            defer { clearPasteboard(ifStillAt: change) }
            try await enroll(T3SavedServer(
                label: local.environment.label, endpointURL: local.endpointURL,
                kind: .local, environmentID: local.environment.id
            ))
        }
    }

    func connectRemote() {
        connect(.remote) { [self] in
            let endpoint = try T3Endpoint.parseRemoteEndpoint(remoteAddress).get()
            guard !servers.contains(where: { $0.endpointURL == endpoint }) else {
                notices[.remote] = "Already connected."
                return
            }
            let environment = try await T3Discovery.environment(at: endpoint)
            try await enroll(T3SavedServer(
                label: environment.label, endpointURL: endpoint,
                kind: .remote, environmentID: environment.id
            ))
            remoteAddress = ""
        }
    }

    func cancelConnection() {
        connection?.cancel()
    }

    func disconnect(_ server: T3SavedServer) {
        servers.removeAll { $0.id == server.id }
        preferences.t3Servers = servers
        snapshot.servers.removeAll { $0.serverID == server.id }
        notices[server.kind] = nil
        updatePolling()
        Task {
            await collector.forget(server.id)
            let grant = try? await keychain.read(server.id)
            do {
                try await keychain.delete(server.id)
            } catch {
                notices[server.kind] = error.localizedDescription
            }
            guard let grant, await T3OAuth.revoke(grant) else {
                notices[server.kind] =
                    "Disconnected, but \(server.label) didn’t confirm that access was revoked."
                return
            }
        }
    }

    private func connect(
        _ kind: T3ServerKind, _ enrollment: @escaping @MainActor () async throws -> Void
    ) {
        guard connecting == nil else { return }
        connecting = kind
        notices[kind] = nil
        connection = Task {
            defer { connecting = nil }
            do {
                try await enrollment()
            } catch {
                guard !Task.isCancelled else { return }
                notices[kind] = error.localizedDescription
            }
        }
    }

    private func enroll(_ server: T3SavedServer) async throws {
        let grant = try await T3OAuth.authorize(server.endpointURL) { url in
            guard NSWorkspace.shared.open(url) else { throw T3Error.unreachable }
        }
        do {
            try Task.checkCancellation()
            try await keychain.write(grant, for: server.id)
        } catch {
            Task { await T3OAuth.revoke(grant) }
            throw error
        }
        await collector.forget(server.id)
        servers.append(server)
        preferences.t3Servers = servers
        if !preferences.t3AutoEnabledOnce {
            preferences.t3AutoEnabledOnce = true
            setShowsColumn(true)
        } else {
            updatePolling()
        }
    }

    private func copy(_ code: T3PairingCode) -> Int {
        let pasteboard = NSPasteboard.general
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        pasteboard.setString(code.credential, forType: .string)
        pasteboard.setString("", forType: .init("org.nspasteboard.TransientType"))
        let change = pasteboard.changeCount
        Task {
            try? await Task.sleep(for: .seconds(code.expiresAt.timeIntervalSinceNow))
            clearPasteboard(ifStillAt: change)
        }
        return change
    }

    private func clearPasteboard(ifStillAt change: Int) {
        if NSPasteboard.general.changeCount == change {
            NSPasteboard.general.clearContents()
        }
    }
}
