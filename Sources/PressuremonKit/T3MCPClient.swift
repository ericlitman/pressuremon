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
    private static let remote = session(local: false)
    private static let local = session(local: true)

    private static func session(local: Bool) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        if local {
            configuration.connectionProxyDictionary = [:]
        }
        return URLSession(
            configuration: configuration, delegate: NoRedirectDelegate(), delegateQueue: nil
        )
    }

    static func json<Value: Decodable>(
        _ request: URLRequest, _ kind: T3ServerKind
    ) async throws -> Value {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try await decoder.decode(Value.self, from: data(request, kind).0)
    }

    static func data(
        _ request: URLRequest, _ kind: T3ServerKind
    ) async throws -> (Data, HTTPURLResponse) {
        let session = kind == .local ? local : remote
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse, response.url == request.url else {
            throw T3Error.mismatch
        }
        switch response.statusCode {
        case 200 ..< 300: return (data, response)
        case 300 ..< 400: throw T3Error.redirected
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

public enum T3Source: Hashable, Sendable {
    case threads(String)
    case links
    case workflows
}

public struct T3Link: Decodable, Sendable {
    public let environmentId: String
    public let label: String
    public let status: String
}

public enum T3SourceReading: Sendable {
    case threads(T3EnvironmentReading)
    case links([T3Link])
    case workflows([T3WorkflowRunSummary])
}

struct T3ListedRun: Decodable {
    let runId: String
    let updatedAt: String
    let detail: String?

    func requiresRead(after prior: T3ListedRun?, running: [T3WorkflowStepSummary]) -> Bool {
        guard let prior else { return true }
        guard updatedAt != prior.updatedAt else { return false }
        guard running.count == 1, running[0].kind != "agent",
              let detail, let previous = prior.detail, detail != previous else { return true }
        return detail.filter { !$0.isNumber } != previous.filter { !$0.isNumber }
    }
}

public actor T3MCPClient {
    private static let protocolVersion = "2025-06-18"
    private let server: T3SavedServer
    private var grant: T3Grant?
    private var sessionID: String?
    private var sequence = 0

    private let source: T3Source
    private var runs: [String: (entry: T3ListedRun, summary: T3WorkflowRunSummary)] = [:]

    public init(server: T3SavedServer, source: T3Source) {
        self.server = server
        self.source = source
    }

    public func collect() async throws -> T3SourceReading {
        try Task.checkCancellation()
        if grant == nil {
            grant = try await T3KeychainStore().read(server)
        }
        do {
            return try await read()
        } catch T3Error.sessionExpired {
            try Task.checkCancellation()
            sessionID = nil
            return try await read()
        }
    }

    private func read() async throws -> T3SourceReading {
        if sessionID == nil {
            try await initialize()
        }
        switch source {
        case let .threads(id):
            return try await .threads(threads(in: id))
        case .links:
            struct Links: Decodable { var links: [T3Link] }
            let result: Links = try await call("t3_environment_links")
            return .links(result.links.filter { $0.environmentId != server.environmentID })
        case .workflows:
            return try await .workflows(workflows())
        }
    }

    private func initialize() async throws {
        struct Hello: Decodable { var protocolVersion: String }
        let (hello, response): (Hello, HTTPURLResponse) = try await post("initialize", [
            "protocolVersion": Self.protocolVersion,
            "capabilities": [String: String](),
            "clientInfo": ["name": "Pressuremon for Mac", "version": "1"],
        ])
        guard hello.protocolVersion == Self.protocolVersion,
              let sessionID = response.value(forHTTPHeaderField: "Mcp-Session-Id")
        else { throw T3Error.invalidResponse }
        try Task.checkCancellation()
        self.sessionID = sessionID
        _ = try await T3HTTP.data(request([
            "jsonrpc": "2.0", "method": "notifications/initialized",
        ]), server.kind)
    }

    private func post<Value: Decodable>(
        _ method: String, _ params: [String: Any]
    ) async throws -> (Value, HTTPURLResponse) {
        sequence += 1
        let identifier = sequence
        let (body, response) = try await T3HTTP.data(request([
            "jsonrpc": "2.0", "id": identifier, "method": method, "params": params,
        ]), server.kind)
        try Task.checkCancellation()
        let isStream = response.mimeType == "text/event-stream"
        let data = isStream ? try Self.event(answering: identifier, in: body) : body
        let reply = try JSONDecoder().decode(Reply<Value>.self, from: data)
        guard reply.id == identifier else { throw T3Error.invalidResponse }
        return (reply.result, response)
    }

    private func request(_ body: [String: Any]) throws -> URLRequest {
        guard let grant else { throw T3Error.expired }
        try Task.checkCancellation()
        var request = try URLRequest(url: T3Discovery.endpoint(for: grant.server))
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("Bearer " + grant.accessToken, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(Self.protocolVersion, forHTTPHeaderField: "MCP-Protocol-Version")
        request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id")
        return request
    }

    static func event(answering identifier: Int, in body: Data) throws -> Data {
        struct Identified: Decodable { var id: Int? }
        var event = Data()
        for line in body.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false) {
            let line = line.last == UInt8(ascii: "\r") ? line.dropLast() : line
            if line.starts(with: "data:".utf8) {
                event += line.dropFirst("data:".utf8.count) + [UInt8(ascii: "\n")]
            } else if line.isEmpty, !event.isEmpty {
                if try JSONDecoder().decode(Identified.self, from: event).id == identifier {
                    return event
                }
                event = Data()
            }
        }
        throw T3Error.invalidResponse
    }

    private func call<Value: Decodable>(
        _ tool: String, _ arguments: [String: Any] = [:]
    ) async throws -> Value {
        let result: ToolResult<Value> = try await post(
            "tools/call", ["name": tool, "arguments": arguments]
        ).0
        return result.value
    }
}

private extension T3MCPClient {
    func threads(in environmentID: String) async throws -> T3EnvironmentReading {
        struct Current: Decodable { var environmentId: String; var label: String }
        let info: T3EnvironmentInfo
        if environmentID == server.environmentID {
            let current: Current = try await call("t3_environment_read")
            guard current.environmentId == environmentID else { throw T3Error.mismatch }
            info = T3EnvironmentInfo(
                id: environmentID,
                label: current.label,
                hostname: server.hostname
            )
        } else {
            info = T3EnvironmentInfo(id: environmentID, label: "")
        }
        struct Page: Decodable { var threads: [T3ThreadSummary]; var nextCursor: Int? }
        let threads = try await T3Pages.collect { (cursor: Int?) in
            var arguments: [String: Any] = [
                "environmentId": environmentID, "allProjects": true, "includeSubagents": true,
                "statuses": T3ActiveStatus.threads, "limit": 100,
            ]
            arguments["cursor"] = cursor
            let page: Page = try await call("t3_thread_list", arguments)
            return (page.threads, page.nextCursor)
        }
        return T3EnvironmentReading(info: info, threads: .threads(threads))
    }

    func workflows() async throws -> [T3WorkflowRunSummary] {
        guard try await toolNames().contains("t3_workflow") else {
            runs.removeAll()
            return []
        }
        var entries: [T3ListedRun] = []
        for status in T3ActiveStatus.workflowRuns {
            do {
                entries += try await workflowRuns(status: status)
            } catch T3Error.tool(code: "invalid_request") where status == "running" {
                runs.removeAll()
                return []
            }
        }
        try Task.checkCancellation()
        let listed = Set(entries.map(\.runId))
        runs = runs.filter { listed.contains($0.key) }
        for entry in entries {
            let cached = runs[entry.runId]
            let summary: T3WorkflowRunSummary
            if let cached, !entry.requiresRead(after: cached.entry, running: cached.summary.steps) {
                summary = cached.summary
            } else {
                summary = try await workflowRun(entry.runId)
                try Task.checkCancellation()
            }
            runs[entry.runId] = (entry, summary)
        }
        return runs.values.map(\.summary)
    }

    func toolNames() async throws -> [String] {
        struct Tool: Decodable { var name: String }
        struct Page: Decodable { var tools: [Tool]; var nextCursor: String? }
        return try await T3Pages.collect { (cursor: String?) in
            let page: Page = try await post("tools/list", cursor.map { ["cursor": $0] } ?? [:]).0
            return (page.tools.map(\.name), page.nextCursor)
        }
    }

    func workflowRuns(status: String) async throws -> [T3ListedRun] {
        struct Page: Decodable { var runs: [T3ListedRun]; var more: Bool }
        return try await T3Pages.collect { (before: String?) in
            var arguments: [String: Any] = ["action": "list", "status": status, "limit": 500]
            arguments["before"] = before
            let page: Page
            do {
                page = try await call("t3_workflow", arguments)
            } catch T3Error.tool(code: "invalid_request") where before != nil {
                throw T3Error.invalidResponse
            }
            guard page.more else { return (page.runs, nil) }
            guard let last = page.runs.last else { throw T3Error.invalidResponse }
            return (page.runs, last.runId)
        }
    }

    func workflowRun(_ runID: String) async throws -> T3WorkflowRunSummary {
        struct Run: Decodable { var status: String }
        struct Detail: Decodable { var run: Run; var steps: [T3WorkflowStepSummary] }
        let detail: Detail = try await call("t3_workflow", ["action": "read", "runId": runID])
        return T3WorkflowRunSummary(
            runId: runID,
            status: detail.run.status,
            steps: detail.steps.filter { $0.status == "running" }
        )
    }
}

public extension T3SavedServer {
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
    private struct ToolError: Decodable { var code: String }
    private struct Content: Decodable { var text: String? }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func decode<T: Decodable>(_: T.Type) throws -> T {
            if container.contains(.structuredContent) {
                return try container.decode(T.self, forKey: .structuredContent)
            }
            let content = try container.decode([Content].self, forKey: .content)
            return try JSONDecoder().decode(T.self, from: Data((content.first?.text ?? "").utf8))
        }
        if try container.decodeIfPresent(Bool.self, forKey: .isError) == true {
            throw T3Error.tool(code: try? decode(ToolError.self).code)
        }
        value = try decode(Value.self)
    }
}
