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
    private static let session = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        return URLSession(
            configuration: configuration, delegate: NoRedirectDelegate(), delegateQueue: nil
        )
    }()

    static func json<Value: Decodable>(_ request: URLRequest) async throws -> Value {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try await decoder.decode(Value.self, from: data(request).0)
    }

    static func data(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse, response.url == request.url else {
            throw T3Error.mismatch
        }
        switch response.statusCode {
        case 200 ..< 300: return (data, response)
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
    private var grant: T3Grant?
    private var sessionID: String?
    private var sequence = 0

    public init(server: T3SavedServer) {
        self.server = server
    }

    public func collect() async -> T3ServerReading {
        var linked: [T3EnvironmentInfo] = []
        do {
            if grant == nil {
                grant = try await T3KeychainStore().read(server.id)
            }
            do {
                return try await read(&linked)
            } catch T3Error.sessionExpired {
                sessionID = nil
                return try await read(&linked)
            }
        } catch {
            sessionID = nil
            let own = T3EnvironmentInfo(
                id: server.environmentID, label: server.label, hostname: server.hostname
            )
            return T3ServerReading(
                serverID: server.id, environmentID: own.id,
                environments: ([own] + linked).map {
                    T3EnvironmentReading(info: $0, threads: .unavailable)
                },
                failure: error is DecodingError ? .invalidResponse
                    : error as? T3Error ?? .unreachable
            )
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
        self.sessionID = sessionID
        _ = try await T3HTTP.data(request([
            "jsonrpc": "2.0", "method": "notifications/initialized",
        ]))
    }

    private func post<Value: Decodable>(
        _ method: String, _ params: [String: Any]
    ) async throws -> (Value, HTTPURLResponse) {
        sequence += 1
        let identifier = sequence
        let (body, response) = try await T3HTTP.data(request([
            "jsonrpc": "2.0", "id": identifier, "method": method, "params": params,
        ]))
        let isStream = response.mimeType == "text/event-stream"
        let data = isStream ? try Self.event(answering: identifier, in: body) : body
        let reply = try JSONDecoder().decode(Reply<Value>.self, from: data)
        guard reply.id == identifier else { throw T3Error.invalidResponse }
        return (reply.result, response)
    }

    private func request(_ body: [String: Any]) throws -> URLRequest {
        guard let grant else { throw T3Error.expired }
        try T3Discovery.verifyLocal(server)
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
    func read(_ linked: inout [T3EnvironmentInfo]) async throws -> T3ServerReading {
        struct Current: Decodable { var environmentId: String; var label: String }
        struct Link: Decodable { var environmentId: String; var label: String; var status: String }
        struct Links: Decodable { var links: [Link] }
        if sessionID == nil {
            try await initialize()
        }
        let current: Current = try await call("t3_environment_read")
        guard current.environmentId == server.environmentID else { throw T3Error.mismatch }
        let response: Links = try await call("t3_environment_links")
        let links = response.links.filter { $0.environmentId != current.environmentId }
            .map { (info: T3EnvironmentInfo(id: $0.environmentId, label: $0.label), link: $0) }
        linked = links.map(\.info)
        async let threads = threads(in: current.environmentId)
        async let workflows = workflows()
        let environments = try await withThrowingTaskGroup(of: T3EnvironmentReading.self) { group in
            for (info, link) in links {
                group.addTask {
                    guard link.status == "reachable" else {
                        return T3EnvironmentReading(info: info, threads: .unavailable)
                    }
                    return try await self.reading(ofLinked: info)
                }
            }
            var environments: [T3EnvironmentReading] = []
            for try await environment in group {
                environments.append(environment)
            }
            return environments
        }
        let own = try await T3EnvironmentReading(
            info: T3EnvironmentInfo(
                id: current.environmentId, label: current.label, hostname: server.hostname
            ),
            threads: .threads(threads)
        )
        return try await T3ServerReading(
            serverID: server.id, environmentID: current.environmentId,
            environments: [own] + environments, workflows: workflows
        )
    }

    func reading(ofLinked info: T3EnvironmentInfo) async throws -> T3EnvironmentReading {
        do {
            return try await T3EnvironmentReading(
                info: info,
                threads: .threads(threads(in: info.id))
            )
        } catch T3Error.sessionExpired {
            throw T3Error.sessionExpired
        } catch {
            try Task.checkCancellation()
            return T3EnvironmentReading(info: info, threads: .unavailable)
        }
    }

    func threads(in environmentID: String) async throws -> [T3ThreadSummary] {
        struct Page: Decodable { var threads: [T3ThreadSummary]; var nextCursor: Int? }
        return try await T3Pages.collect { (cursor: Int?) in
            var arguments: [String: Any] = [
                "environmentId": environmentID, "allProjects": true, "includeSubagents": true,
                "statuses": T3ActiveStatus.threads, "limit": 100,
            ]
            arguments["cursor"] = cursor
            let page: Page = try await call("t3_thread_list", arguments)
            return (page.threads, page.nextCursor)
        }
    }

    func workflows() async throws -> [T3WorkflowRunSummary]? {
        guard try await toolNames().contains("t3_workflow") else { return nil }
        async let waiting = workflowRunIDs(status: "waiting")
        async let paused = workflowRunIDs(status: "paused")
        let running: [String]
        do {
            running = try await workflowRunIDs(status: "running")
        } catch T3Error.toolError {
            return nil
        }
        let runIDs = try await Set(running + waiting + paused)
        return try await withThrowingTaskGroup(of: T3WorkflowRunSummary.self) { group in
            for runID in runIDs {
                group.addTask { try await self.workflowRun(runID) }
            }
            var runs: [T3WorkflowRunSummary] = []
            for try await run in group {
                runs.append(run)
            }
            return runs
        }
    }

    func toolNames() async throws -> [String] {
        struct Tool: Decodable { var name: String }
        struct Page: Decodable { var tools: [Tool]; var nextCursor: String? }
        return try await T3Pages.collect { (cursor: String?) in
            let page: Page = try await post("tools/list", cursor.map { ["cursor": $0] } ?? [:]).0
            return (page.tools.map(\.name), page.nextCursor)
        }
    }

    func workflowRunIDs(status: String) async throws -> [String] {
        struct Run: Decodable { var runId: String }
        struct Page: Decodable { var runs: [Run]; var more: Bool }
        return try await T3Pages.collect { (before: String?) in
            var arguments: [String: Any] = ["action": "list", "status": status, "limit": 500]
            arguments["before"] = before
            let page: Page
            do {
                page = try await call("t3_workflow", arguments)
            } catch T3Error.toolError where before != nil {
                throw T3Error.invalidResponse
            }
            guard page.more else { return (page.runs.map(\.runId), nil) }
            guard let last = page.runs.last else { throw T3Error.invalidResponse }
            return (page.runs.map(\.runId), last.runId)
        }
    }

    func workflowRun(_ runID: String) async throws -> T3WorkflowRunSummary {
        struct Run: Decodable { var status: String }
        struct Detail: Decodable { var run: Run; var steps: [T3WorkflowStepSummary] }
        let detail: Detail = try await call("t3_workflow", ["action": "read", "runId": runID])
        return T3WorkflowRunSummary(runId: runID, status: detail.run.status, steps: detail.steps)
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
            throw T3Error.toolError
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
