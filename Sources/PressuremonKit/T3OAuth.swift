import CryptoKit
import Foundation
import Network
import Security

public struct T3AuthorizationMetadata: Sendable, Equatable {
    public var issuer: String
    public var authorizationEndpoint: URL
    public var tokenEndpoint: URL
    public var registrationEndpoint: URL
    public var revocationEndpoint: URL?
}

public enum T3OAuth {
    public static let scope = "orchestration:read"

    @concurrent public static func metadata(for endpoint: URL) async throws
        -> T3AuthorizationMetadata
    {
        struct ProtectedResource: Decodable {
            var resource: String
            var authorizationServers: [String]
        }
        struct AuthorizationServer: Decodable {
            var issuer: String
            var authorizationEndpoint: URL
            var tokenEndpoint: URL
            var registrationEndpoint: URL
            var revocationEndpoint: URL?
            var codeChallengeMethodsSupported: [String]
        }
        let issuer = T3HTTP.origin(of: endpoint)
        let resource: ProtectedResource = try await T3HTTP.json(URLRequest(
            url: T3HTTP.sibling(of: endpoint, "/.well-known/oauth-protected-resource")
        ))
        guard resource.resource == endpoint.absoluteString,
              resource.authorizationServers.contains(issuer) else { throw T3Error.mismatch }
        let server: AuthorizationServer = try await T3HTTP.json(URLRequest(
            url: T3HTTP.sibling(of: endpoint, "/.well-known/oauth-authorization-server")
        ))
        let addresses = [server.authorizationEndpoint, server.tokenEndpoint,
                         server.registrationEndpoint, server.revocationEndpoint]
        guard server.issuer == issuer,
              server.codeChallengeMethodsSupported.contains("S256"),
              addresses.compactMap(\.self).allSatisfy({ T3HTTP.origin(of: $0) == issuer })
        else { throw T3Error.mismatch }
        return T3AuthorizationMetadata(
            issuer: issuer, authorizationEndpoint: server.authorizationEndpoint,
            tokenEndpoint: server.tokenEndpoint,
            registrationEndpoint: server.registrationEndpoint,
            revocationEndpoint: server.revocationEndpoint
        )
    }

    @concurrent public static func authorize(
        _ server: T3SavedServer, open: @Sendable (URL) async throws -> Void
    ) async throws -> T3Grant {
        let endpoint = server.endpointURL
        let metadata = try await metadata(for: endpoint)
        let listener = try T3CallbackListener()
        defer { listener.cancel() }
        let redirect = try await listener.start()
        let clientID = try await register(metadata.registrationEndpoint, redirect: redirect)
        let verifier = randomToken()
        let state = randomToken()
        let shared = ["client_id": clientID, "redirect_uri": redirect.absoluteString,
                      "resource": endpoint.absoluteString]
        let query = shared.merging([
            "response_type": "code", "scope": scope, "state": state,
            "code_challenge": base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))),
            "code_challenge_method": "S256",
        ]) { $1 }
        try await open(authorizationURL(metadata.authorizationEndpoint, query))
        let code = try await T3Callback.validateCallback(
            listener.callback(), redirect: redirect, state: state, issuer: metadata.issuer
        ).get()
        let grant = try await exchange(shared.merging([
            "grant_type": "authorization_code", "code": code, "code_verifier": verifier,
        ]) { $1 }, clientID: clientID, metadata: metadata)
        guard grant.scope == scope else {
            _ = await revoke(grant, from: server)
            throw T3Error.notReadOnly
        }
        return grant
    }

    @concurrent public static func revoke(
        _ grant: T3Grant, from server: T3SavedServer
    ) async -> Bool {
        guard let endpoint = grant.revocationEndpoint,
              await (try? T3Discovery.verifyLoopback(server)) != nil else { return false }
        var isRevoked = true
        for (hint, token) in [
            ("refresh_token", grant.refreshToken), ("access_token", grant.accessToken),
        ] {
            guard let token else { continue }
            let request = form(endpoint, [
                "token": token, "token_type_hint": hint, "client_id": grant.clientID,
            ])
            if await (try? T3HTTP.data(request)) == nil {
                isRevoked = false
            }
        }
        return isRevoked
    }

    private static func register(_ endpoint: URL, redirect: URL) async throws -> String {
        struct Client: Decodable { var clientId: String }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "client_name": "Pressuremon for Mac",
            "redirect_uris": [redirect.absoluteString],
            "token_endpoint_auth_method": "none",
            "grant_types": ["authorization_code"],
            "response_types": ["code"],
        ])
        let client: Client = try await T3HTTP.json(request)
        return client.clientId
    }

    private static func exchange(
        _ fields: [String: String], clientID: String, metadata: T3AuthorizationMetadata
    ) async throws -> T3Grant {
        struct Token: Decodable {
            var accessToken: String
            var refreshToken: String?
            var tokenType: String
            var expiresIn: Double?
            var scope: String?
        }
        let token: Token = try await T3HTTP.json(form(metadata.tokenEndpoint, fields))
        guard !token.accessToken.isEmpty, token.tokenType.lowercased() == "bearer" else {
            throw T3Error.invalidResponse
        }
        return T3Grant(
            accessToken: token.accessToken, refreshToken: token.refreshToken,
            clientID: clientID, issuer: metadata.issuer, tokenEndpoint: metadata.tokenEndpoint,
            revocationEndpoint: metadata.revocationEndpoint, scope: token.scope ?? scope,
            expiresAt: token.expiresIn.map { Date.now.addingTimeInterval($0) }
        )
    }

    static func authorizationURL(_ endpoint: URL, _ fields: [String: String]) -> URL {
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: true)!
        components.percentEncodedQuery = [components.percentEncodedQuery, formEncoded(fields)]
            .compactMap(\.self).joined(separator: "&")
        return components.url!
    }

    private static func form(_ endpoint: URL, _ fields: [String: String]) -> URLRequest {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue(
            "application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type"
        )
        request.httpBody = Data(formEncoded(fields).utf8)
        return request
    }

    private static func formEncoded(_ fields: [String: String]) -> String {
        fields.map { name, value in
            name + "=" + value.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        }.joined(separator: "&")
    }

    private static func randomToken() -> String {
        base64URL(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

public struct T3KeychainStore: Sendable {
    public init() {}

    @concurrent public func read(_ serverID: String) async throws -> T3Grant? {
        var query = query(serverID)
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status != errSecItemNotFound else { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw T3Error.keychain(status)
        }
        return try JSONDecoder().decode(T3Grant.self, from: data)
    }

    @concurrent public func write(_ grant: T3Grant, for serverID: String) async throws {
        try await delete(serverID)
        var item = query(serverID)
        item[kSecValueData as String] = try JSONEncoder().encode(grant)
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw T3Error.keychain(status) }
    }

    @concurrent public func delete(_ serverID: String) async throws {
        let status = SecItemDelete(query(serverID) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw T3Error.keychain(status)
        }
    }

    private func query(_ serverID: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.mobilyze.pressuremon.t3-oauth",
         kSecAttrAccount as String: serverID]
    }
}

private final class T3CallbackListener: Sendable {
    private let listener: NWListener
    private let ports = AsyncThrowingStream<UInt16, Error>.makeStream()
    private let targets = AsyncThrowingStream<String, Error>.makeStream()
    private let queue = DispatchQueue(label: "com.mobilyze.pressuremon.t3-callback")

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> URL {
        listener.stateUpdateHandler = { [listener, ports, targets] state in
            switch state {
            case .ready: ports.continuation.yield(listener.port!.rawValue)
            case let .failed(error):
                ports.continuation.finish(throwing: error)
                targets.continuation.finish(throwing: error)
            default: break
            }
        }
        listener.newConnectionHandler = { [queue, targets] connection in
            connection.start(queue: queue)
            Self.receive(on: connection, after: Data()) { targets.continuation.yield($0) }
        }
        listener.start(queue: queue)
        for try await port in ports.stream {
            return URL(string: "http://127.0.0.1:\(port)/callback")!
        }
        throw CancellationError()
    }

    func callback() async throws -> URL {
        let redirect = URL(string: "http://127.0.0.1:\(listener.port!.rawValue)")!
        for try await target in targets.stream {
            guard let url = URL(string: target, relativeTo: redirect)?.absoluteURL else {
                throw T3CallbackError.wrongRedirect
            }
            return url
        }
        throw CancellationError()
    }

    func cancel() {
        listener.stateUpdateHandler = nil
        listener.cancel()
    }

    private static func receive(
        on connection: NWConnection, after received: Data,
        deliver: @escaping @Sendable (String) -> Void
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, done, _ in
            guard let data else { return connection.cancel() }
            let request = received + data
            guard request.count <= 65536 else { return connection.cancel() }
            guard request.contains(UInt8(ascii: "\n")) else {
                return done ? connection.cancel()
                    : receive(on: connection, after: request, deliver: deliver)
            }
            let line = request.prefix { $0 != UInt8(ascii: "\n") }
            let fields = (String(bytes: line, encoding: .utf8) ?? "").split(separator: " ")
            let target = fields.count > 1 && fields[0] == "GET" ? String(fields[1]) : ""
            let isCallback = target.hasPrefix("/callback?")
            let body = isCallback ? "Return to Pressuremon." : "Not found."
            let response = "HTTP/1.1 \(isCallback ? "200 OK" : "404 Not Found")\r\n"
                + "Content-Type: text/html; charset=utf-8\r\nConnection: close\r\n\r\n"
                + "<!doctype html><title>Pressuremon</title><p>\(body)</p>"
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
                connection.cancel()
                if isCallback {
                    deliver(target)
                }
            })
        }
    }
}
