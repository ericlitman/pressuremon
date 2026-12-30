import Foundation
import SystemConfiguration

final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _: URLSession, task _: URLSessionTask,
        willPerformHTTPRedirection _: HTTPURLResponse, newRequest _: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

enum T3HTTP {
    private static let session = URLSession(
        configuration: .ephemeral, delegate: NoRedirectDelegate(), delegateQueue: nil
    )

    static func json<Value: Decodable>(_ request: URLRequest) async throws -> Value {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try await decoder.decode(Value.self, from: data(request))
    }

    static func data(_ request: URLRequest) async throws -> Data {
        let (bytes, _) = try await bytes(request)
        return try await bytes.reduce(into: Data()) { $0.append($1) }
    }

    static func bytes(_ request: URLRequest) async throws
        -> (URLSession.AsyncBytes, HTTPURLResponse)
    {
        let (bytes, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse, response.url == request.url else {
            throw T3Error.mismatch
        }
        switch response.statusCode {
        case 200 ..< 300: return (bytes, response)
        case 401: throw T3Error.expired
        case 403: throw T3Error.denied
        case 404 where request.value(forHTTPHeaderField: "Mcp-Session-Id") != nil:
            throw T3Error.sessionExpired
        default: throw T3Error.invalidResponse
        }
    }

    static func origin(of url: URL) -> String {
        sibling(of: url, "").absoluteString
    }

    static func sibling(of url: URL, _ path: String) -> URL {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: true)!
        components.path = path
        components.query = nil
        components.fragment = nil
        return components.url!
    }
}

enum T3Pages {
    static func collect<Item, Cursor: Hashable>(
        _ fetch: (Cursor?) async throws -> (items: [Item], next: Cursor?)
    ) async throws -> [Item] {
        var items: [Item] = []
        var seen: Set<Cursor> = []
        var cursor: Cursor?
        repeat {
            let page = try await fetch(cursor)
            items += page.items
            cursor = page.next
            if let cursor, !seen.insert(cursor).inserted {
                throw T3Error.repeatedCursor
            }
        } while cursor != nil
        return items
    }
}

public actor T3MCPClient {
    private static let protocolVersion = "2025-06-18"
    private let server: T3SavedServer
    private let grant: T3Grant
    private var sessionID: String?
    private var sequence = 0

    public init(server: T3SavedServer, grant: T3Grant) throws {
        guard grant.issuer == T3HTTP.origin(of: server.endpointURL) else {
            throw T3Error.mismatch
        }
        self.server = server
        self.grant = grant
    }

    private func initialize() async throws -> String {
        struct Hello: Decodable { var protocolVersion: String }
        let (hello, response): (Hello, HTTPURLResponse) = try await post("initialize", [
            "protocolVersion": Self.protocolVersion,
            "capabilities": [String: String](),
            "clientInfo": ["name": "Pressuremon for Mac", "version": "1"],
        ], sessionID: nil)
        guard hello.protocolVersion == Self.protocolVersion,
              let sessionID = response.value(forHTTPHeaderField: "Mcp-Session-Id")
        else { throw T3Error.invalidResponse }
        _ = try await T3HTTP.data(request([
            "jsonrpc": "2.0", "method": "notifications/initialized",
        ], sessionID: sessionID))
        self.sessionID = sessionID
        return sessionID
    }

    private func send<Value: Decodable>(
        _ method: String, _ params: [String: Any]
    ) async throws -> Value {
        let current = if let sessionID {
            sessionID
        } else {
            try await initialize()
        }
        do {
            return try await post(method, params, sessionID: current).0
        } catch T3Error.sessionExpired {
            let renewed = if let sessionID, sessionID != current {
                sessionID
            } else {
                try await initialize()
            }
            return try await post(method, params, sessionID: renewed).0
        }
    }

    private func post<Value: Decodable>(
        _ method: String, _ params: [String: Any], sessionID: String?
    ) async throws -> (Value, HTTPURLResponse) {
        sequence += 1
        let identifier = sequence
        let (bytes, response) = try await T3HTTP.bytes(request([
            "jsonrpc": "2.0", "id": identifier, "method": method, "params": params,
        ], sessionID: sessionID))
        let isStream = response.mimeType == "text/event-stream"
        let data = isStream
            ? try await Self.event(answering: identifier, in: bytes)
            : try await bytes.reduce(into: Data()) { $0.append($1) }
        let reply = try JSONDecoder().decode(Reply<Value>.self, from: data)
        guard reply.id == identifier else { throw T3Error.invalidResponse }
        return (reply.result, response)
    }

    private func request(_ body: [String: Any], sessionID: String?) throws -> URLRequest {
        if let expiresAt = grant.expiresAt, expiresAt <= .now {
            throw T3Error.expired
        }
        var request = URLRequest(url: server.endpointURL)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("Bearer " + grant.accessToken, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(Self.protocolVersion, forHTTPHeaderField: "MCP-Protocol-Version")
        request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id")
        return request
    }

    private static func event(
        answering identifier: Int, in bytes: URLSession.AsyncBytes
    ) async throws -> Data {
        struct Identified: Decodable { var id: Int? }
        var line = Data()
        var event = Data()
        for try await byte in bytes where byte != UInt8(ascii: "\r") {
            guard byte == UInt8(ascii: "\n") else {
                line.append(byte)
                continue
            }
            if line.starts(with: "data:".utf8) {
                event += line.dropFirst("data:".utf8.count) + [byte]
            } else if line.isEmpty, !event.isEmpty {
                if try JSONDecoder().decode(Identified.self, from: event).id == identifier {
                    return event
                }
                event = Data()
            }
            line = Data()
        }
        throw T3Error.invalidResponse
    }

    private func call<Value: Decodable>(
        _ tool: String, _ arguments: [String: Any] = [:]
    ) async throws -> Value {
        let result: ToolResult<Value> = try await send(
            "tools/call", ["name": tool, "arguments": arguments]
        )
        return result.value
    }
}

extension T3MCPClient {
    func collect() async throws -> T3ServerReading {
        struct Current: Decodable { var environmentId: String; var label: String }
        struct Link: Decodable { var environmentId: String; var label: String; var status: String }
        struct Links: Decodable { var links: [Link] }
        let current: Current = try await call("t3_environment_read")
        guard current.environmentId == server.environmentID else { throw T3Error.mismatch }
        let links: Links = try await call("t3_environment_links")
        async let workflows = workflows()
        let own = T3EnvironmentInfo(
            id: current.environmentId, label: current.label, hostname: server.hostname
        )
        let environments = try await withThrowingTaskGroup(of: T3EnvironmentReading.self) { group in
            group.addTask { try await self.reading(of: own) }
            for link in links.links where link.environmentId != own.id {
                let info = T3EnvironmentInfo(id: link.environmentId, label: link.label)
                group.addTask {
                    guard link.status == "reachable" else {
                        return T3EnvironmentReading(info: info, threads: .unavailable)
                    }
                    return try await self.reading(of: info)
                }
            }
            var environments: [T3EnvironmentReading] = []
            for try await environment in group {
                environments.append(environment)
            }
            return environments
        }
        return try await T3ServerReading(
            serverID: server.id, origin: grant.issuer, environmentID: own.id,
            environments: environments, workflows: workflows
        )
    }

    private func reading(of info: T3EnvironmentInfo) async throws -> T3EnvironmentReading {
        struct Page: Decodable { var threads: [T3ThreadSummary]; var nextCursor: Int? }
        do {
            let threads = try await T3Pages.collect { (cursor: Int?) in
                var arguments: [String: Any] = [
                    "environmentId": info.id, "allProjects": true, "includeSubagents": true,
                    "statuses": T3ActiveStatus.threads, "limit": 100,
                ]
                arguments["cursor"] = cursor
                let page: Page = try await call("t3_thread_list", arguments)
                return (page.threads, page.nextCursor)
            }
            return T3EnvironmentReading(info: info, threads: .threads(threads))
        } catch {
            try Task.checkCancellation()
            return T3EnvironmentReading(info: info, threads: .unavailable)
        }
    }

    private func workflows() async throws -> T3WorkflowReading {
        do {
            guard try await toolNames().contains("t3_workflow") else { return .unsupported }
            var runs: [String: T3WorkflowRunSummary] = [:]
            for status in T3ActiveStatus.workflowRuns {
                for runID in try await workflowRunIDs(status: status) {
                    runs[runID] = try await workflowRun(runID)
                }
            }
            return .runs(Array(runs.values))
        } catch {
            try Task.checkCancellation()
            return .unavailable
        }
    }

    private func toolNames() async throws -> [String] {
        struct Tool: Decodable { var name: String }
        struct Page: Decodable { var tools: [Tool]; var nextCursor: String? }
        return try await T3Pages.collect { (cursor: String?) in
            let page: Page = try await send("tools/list", cursor.map { ["cursor": $0] } ?? [:])
            return (page.tools.map(\.name), page.nextCursor)
        }
    }

    private func workflowRunIDs(status: String) async throws -> [String] {
        struct Run: Decodable { var runId: String }
        struct Page: Decodable { var runs: [Run]; var more: Bool }
        return try await T3Pages.collect { (before: String?) in
            var arguments: [String: Any] = ["action": "list", "status": status, "limit": 500]
            arguments["before"] = before
            let page: Page = try await call("t3_workflow", arguments)
            guard page.more else { return (page.runs.map(\.runId), nil) }
            guard let last = page.runs.last else { throw T3Error.invalidResponse }
            return (page.runs.map(\.runId), last.runId)
        }
    }

    private func workflowRun(_ runID: String) async throws -> T3WorkflowRunSummary {
        struct Run: Decodable { var status: String }
        struct Detail: Decodable { var run: Run; var steps: [T3WorkflowStepSummary] }
        let detail: Detail = try await call("t3_workflow", ["action": "read", "runId": runID])
        return T3WorkflowRunSummary(runId: runID, status: detail.run.status, steps: detail.steps)
    }
}

public actor T3FleetCollector {
    private let keychain = T3KeychainStore()
    private var clients: [T3SavedServer.ID: T3MCPClient] = [:]

    public init() {}

    public func collect(_ servers: [T3SavedServer]) async throws -> T3FleetSnapshot {
        let readings = await withTaskGroup(of: T3ServerReading.self) { group in
            for server in servers {
                group.addTask { await self.reading(of: server) }
            }
            var readings: [T3ServerReading] = []
            for await reading in group {
                readings.append(reading)
            }
            return readings
        }
        try Task.checkCancellation()
        return T3FleetSnapshot(servers: readings)
    }

    public func forget(_ serverID: T3SavedServer.ID) {
        clients[serverID] = nil
    }

    private func reading(of server: T3SavedServer) async -> T3ServerReading {
        do {
            return try await client(for: server).collect()
        } catch {
            let failure = error is DecodingError ? .invalidResponse
                : error as? T3Error ?? .unreachable
            let info = T3EnvironmentInfo(
                id: server.environmentID, label: server.label, hostname: server.hostname
            )
            return T3ServerReading(
                serverID: server.id, origin: T3HTTP.origin(of: server.endpointURL),
                environmentID: server.environmentID,
                environments: [T3EnvironmentReading(info: info, threads: .unavailable)],
                workflows: .unavailable, failure: failure
            )
        }
    }

    private func client(for server: T3SavedServer) async throws -> T3MCPClient {
        if let client = clients[server.id] {
            return client
        }
        guard let grant = try await keychain.read(server.id) else { throw T3Error.expired }
        let client = try T3MCPClient(server: server, grant: grant)
        clients[server.id] = client
        return client
    }
}

private extension T3SavedServer {
    var hostname: String? {
        kind == .local ? SCDynamicStoreCopyLocalHostName(nil) as String? : endpointURL.host
    }
}

private struct Reply<Value: Decodable>: Decodable {
    var id: Int
    var result: Value
}

private struct ToolResult<Value: Decodable>: Decodable {
    var value: Value

    private enum CodingKeys: String, CodingKey { case isError, structuredContent, content }
    private struct Content: Decodable { var text: String? }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard try container.decodeIfPresent(Bool.self, forKey: .isError) != true else {
            throw T3Error.invalidResponse
        }
        if container.contains(.structuredContent) {
            value = try container.decode(Value.self, forKey: .structuredContent)
        } else {
            let content = try container.decode([Content].self, forKey: .content)
            value = try JSONDecoder().decode(
                Value.self, from: Data((content.first?.text ?? "").utf8)
            )
        }
    }
}
