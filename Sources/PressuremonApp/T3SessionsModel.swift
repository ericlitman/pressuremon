import AppKit
import Combine
import PressuremonKit

@MainActor
final class T3SessionsModel: ObservableObject {
    @Published private(set) var servers: [T3SavedServer]
    @Published private(set) var showsColumn: Bool
    @Published private(set) var drawsColumn = false
    @Published private(set) var localServer: T3SavedServer?
    @Published private(set) var discoveryStatus = "Checking…"
    @Published private(set) var connecting: T3ServerKind?
    @Published private(set) var notices: [T3ServerKind: String] = [:]
    @Published var remoteAddress = ""
    private let preferences: PreferencesStore
    private let keychain = T3KeychainStore()
    private var popoverIsOpen = false
    private var timer: Task<Void, Never>?
    private var polls: [String: T3ServerPoll] = [:]
    private var disconnecting: Set<String> = []
    private var discovering: Task<Void, Never>?
    private var connection: Task<Void, Never>?

    init(preferences: PreferencesStore) {
        self.preferences = preferences
        servers = preferences.t3Servers
        showsColumn = preferences.showT3SessionsColumn
        $showsColumn.combineLatest($servers, $localServer)
            .map { shows, saved, local in shows && (!saved.isEmpty || local != nil) }
            .assign(to: &$drawsColumn)
    }

    var snapshot: T3FleetSnapshot {
        T3FleetSnapshot(servers: polls.values.map(\.reading))
    }

    func poll(for server: T3SavedServer) -> T3ServerPoll? {
        polls[server.id]
    }

    func handlePopoverOpened() {
        popoverIsOpen = true
        discoverLocal()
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

    func refresh() {
        for poll in polls.values {
            poll.forgetWorkflows()
        }
        tick()
    }

    private func updatePolling() {
        timer?.cancel()
        guard popoverIsOpen, showsColumn, !servers.isEmpty else {
            for poll in polls.values {
                poll.stop()
            }
            return
        }
        tick()
        timer = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled else { return }
                tick()
            }
        }
    }

    private func tick() {
        guard popoverIsOpen, showsColumn else { return }
        for server in servers where !disconnecting.contains(server.id) {
            if polls[server.id] == nil {
                polls[server.id] = T3ServerPoll(server: server) { [weak self] in
                    self?.objectWillChange.send()
                }
            }
            polls[server.id]?.tick()
        }
    }

    func discoverLocal() {
        discovering?.cancel()
        discovering = Task {
            _ = try? await readLocalServer()
        }
    }

    private func readLocalServer() async throws -> T3SavedServer {
        do {
            let server = try await T3Discovery.discover()
            try Task.checkCancellation()
            localServer = server
            discoveryStatus = "T3 is running"
            return server
        } catch {
            try Task.checkCancellation()
            localServer = nil
            discoveryStatus = (error as? T3Error ?? .unreachable).localizedDescription
            throw error
        }
    }
}

extension T3SessionsModel {
    func connectLocal() {
        connect(.local) { [self] in
            discovering?.cancel()
            let server = try await readLocalServer()
            try requireUnconnected(server)
            let code = try await T3Discovery.createPairingCode(
                ttl: "2m", label: "Pressuremon", scope: T3OAuth.scope
            )
            try Task.checkCancellation()
            let change = copy(code)
            let expiry = Task {
                try await Task.sleep(for: .seconds(120))
                clearPasteboard(ifStillAt: change)
            }
            defer {
                expiry.cancel()
                clearPasteboard(ifStillAt: change)
            }
            try await enroll(server)
        }
    }

    func connectRemote() {
        connect(.remote) { [self] in
            let server = try await T3Discovery.discoverRemote(remoteAddress)
            try requireUnconnected(server)
            try await enroll(server)
            remoteAddress = ""
        }
    }

    func cancelConnection() {
        connection?.cancel()
    }

    func disconnect(_ server: T3SavedServer) {
        guard disconnecting.insert(server.id).inserted else { return }
        notices[server.kind] = nil
        polls[server.id]?.stop()
        Task {
            let grant = try? await keychain.read(server.id)
            do {
                try await keychain.delete(server.id)
                polls[server.id] = nil
                servers.removeAll { $0.id == server.id }
                preferences.t3Servers = servers
                revoke(grant, for: server)
            } catch {
                notices[server.kind] = error.localizedDescription
            }
            disconnecting.remove(server.id)
            updatePolling()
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

    private func requireUnconnected(_ server: T3SavedServer) throws {
        guard !servers.contains(where: {
            $0.id == server.id || $0.environmentID == server.environmentID
        }) else { throw T3Error.alreadyConnected }
    }

    private func enroll(_ server: T3SavedServer) async throws {
        let (grant, scope) = try await T3OAuth.authorize(server) { url in
            guard NSWorkspace.shared.open(url) else { throw T3Error.unreachable }
        }
        do {
            try Task.checkCancellation()
            guard scope == T3OAuth.scope else { throw T3Error.notReadOnly }
            try await keychain.write(grant)
        } catch {
            revoke(grant, for: server)
            throw error
        }
        servers.append(server)
        preferences.t3Servers = servers
        updatePolling()
    }

    private func revoke(_ grant: T3Grant?, for server: T3SavedServer) {
        Task {
            guard let grant, await T3OAuth.revoke(grant) else {
                let notice = "\(server.label) didn’t confirm that access was revoked."
                notices[server.kind] = [notices[server.kind], notice].compactMap(\.self)
                    .joined(separator: " ")
                return
            }
        }
    }

    private func copy(_ code: String) -> Int {
        let pasteboard = NSPasteboard.general
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        pasteboard.setString(code, forType: .string)
        pasteboard.setString("", forType: .init("org.nspasteboard.TransientType"))
        return pasteboard.changeCount
    }

    private func clearPasteboard(ifStillAt change: Int) {
        if NSPasteboard.general.changeCount == change {
            NSPasteboard.general.clearContents()
        }
    }
}
