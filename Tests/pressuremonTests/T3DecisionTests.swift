import Foundation
@testable import PressuremonKit
import Testing

struct T3DecisionTests {
    @Test(arguments: [
        ("https://studio2.tail.ts.net:9449/mcp", .success("https://studio2.tail.ts.net:9449/mcp")),
        (" HTTPS://Studio2.Tail.ts.net:443/ ", .success("https://studio2.tail.ts.net/mcp")),
        ("https://studio2.tail.ts.net", .success("https://studio2.tail.ts.net/mcp")),
        ("", .failure(.empty)),
        ("http://studio2.tail.ts.net:9449/mcp", .failure(.notHTTPS)),
        ("http://100.64.0.1:3773/mcp", .failure(.notHTTPS)),
        ("https+insecure://studio2:9449/mcp", .failure(.notHTTPS)),
        ("studio2.tail.ts.net/mcp", .failure(.notHTTPS)),
        ("https:///mcp", .failure(.invalidAddress)),
        ("https://me:pw@studio2.tail.ts.net/mcp", .failure(.credentials)),
        ("https://studio2.tail.ts.net/mcp?a=1", .failure(.queryOrFragment)),
        ("https://studio2.tail.ts.net/mcp#a", .failure(.queryOrFragment)),
        ("https://studio2.tail.ts.net/other", .failure(.unsupportedPath)),
    ] as [(String, Result<String, T3EndpointError>)])
    func remoteEndpoint(input: String, expected: Result<String, T3EndpointError>) {
        #expect(T3Endpoint.parseRemoteEndpoint(input).map(\.absoluteString) == expected)
    }

    @Test(arguments: [
        ("/callback?code=c&state=s&iss=https://t3", .success("c")),
        ("/callback?code=c&iss=https://t3", .failure(.stateMismatch)),
        ("/callback?code=c&state=x&iss=https://t3", .failure(.stateMismatch)),
        ("/callback?code=c&state=s&state=s&iss=https://t3", .failure(.duplicateParameter)),
        ("/callback?code=c&state=s", .failure(.issuerMismatch)),
        ("/callback?code=c&state=s&iss=https://other", .failure(.issuerMismatch)),
        ("/callback?code=c&state=s&iss=https://t3&iss=https://t3", .failure(.duplicateParameter)),
        ("/callback?code=&state=s&iss=https://t3", .failure(.missingCode)),
        ("/callback?state=s&iss=https://t3", .failure(.missingCode)),
        ("/callback?error=access_denied&state=s&iss=https://t3", .failure(.denied)),
        ("/other?code=c&state=s&iss=https://t3", .failure(.wrongRedirect)),
        ("//localhost:9/callback?code=c&state=s&iss=https://t3", .failure(.wrongRedirect)),
    ] as [(String, Result<String, T3CallbackError>)])
    func callback(target: String, expected: Result<String, T3CallbackError>) throws {
        let redirect = try #require(URL(string: "http://127.0.0.1:9/callback"))
        let url = try #require(URL(string: target, relativeTo: redirect)?.absoluteURL)
        #expect(T3Callback.validateCallback(
            url, redirect: redirect, state: "s", issuer: "https://t3"
        ) == expected)
    }

    struct MatchRow {
        var name: String
        var hosts: [HostTelemetry]
        var environments: [T3EnvironmentInfo]
        var unavailable: Set<String> = []
        var expected: [String: T3HostSessionState]
    }

    static let matchRows = [
        MatchRow(
            name: "FQDN beats short hostname on another host",
            hosts: [HostTelemetry(id: "a", nodeName: "a", tailscaleDNS: "Studio.one.ts.net."),
                    HostTelemetry(id: "b", nodeName: "studio")],
            environments: [T3EnvironmentInfo(id: "e", label: "x", hostname: "studio.one.ts.net")],
            expected: ["a": .count(1)]
        ),
        MatchRow(
            name: "Short hostname beats label",
            hosts: [HostTelemetry(id: "a", nodeName: "studio"),
                    HostTelemetry(id: "b", nodeName: "mini")],
            environments: [T3EnvironmentInfo(id: "e", label: "mini", hostname: "Studio.local")],
            expected: ["a": .count(1)]
        ),
        MatchRow(
            name: "Two hosts share a short name",
            hosts: [HostTelemetry(id: "a", nodeName: "x", tailscaleDNS: "studio.one.ts.net"),
                    HostTelemetry(id: "b", nodeName: "y", tailscaleDNS: "studio.two.ts.net")],
            environments: [T3EnvironmentInfo(id: "e", label: "x", hostname: "studio")],
            expected: [:]
        ),
        MatchRow(
            name: "Duplicate labels resolve by FQDN",
            hosts: [HostTelemetry(id: "a", nodeName: "x", tailscaleDNS: "studio.one.ts.net"),
                    HostTelemetry(id: "b", nodeName: "y", tailscaleDNS: "studio.two.ts.net")],
            environments: [
                T3EnvironmentInfo(id: "e", label: "studio", hostname: "studio.one.ts.net"),
                T3EnvironmentInfo(id: "f", label: "studio", hostname: "studio.two.ts.net"),
                T3EnvironmentInfo(id: "g", label: "studio"),
            ],
            expected: ["a": .count(1), "b": .count(1)]
        ),
        MatchRow(
            name: "IP addresses have no short name",
            hosts: [HostTelemetry(id: "a", nodeName: "100.64.0.1")],
            environments: [T3EnvironmentInfo(id: "e", label: "x", hostname: "100.64.0.2")],
            expected: [:]
        ),
        MatchRow(
            name: "A stale link and a live environment match one host",
            hosts: [HostTelemetry(id: "studio")],
            environments: [
                T3EnvironmentInfo(id: "old", label: "studio"),
                T3EnvironmentInfo(id: "new", label: "studio"),
            ],
            unavailable: ["old"], expected: ["studio": .count(1)]
        ),
        MatchRow(
            name: "Two live environments match one host",
            hosts: [HostTelemetry(id: "studio")],
            environments: [
                T3EnvironmentInfo(id: "one", label: "studio"),
                T3EnvironmentInfo(id: "two", label: "studio"),
            ],
            expected: ["studio": .count(2)]
        ),
        MatchRow(
            name: "Display name is ignored",
            hosts: [HostTelemetry(id: "a", nodeName: "node", displayName: "mini")],
            environments: [T3EnvironmentInfo(id: "e", label: "mini")],
            expected: [:]
        ),
    ]

    @Test(arguments: matchRows)
    func hostMatching(row: MatchRow) {
        let environments = row.environments.map { info in
            T3EnvironmentReading(
                info: info, threads: row.unavailable.contains(info.id) ? .unavailable
                    : .threads([T3ThreadSummary(threadId: "t", status: "running")])
            )
        }
        let snapshot = T3FleetSnapshot(servers: [T3ServerReading(
            serverID: "s", environmentID: "s", environments: environments
        )])
        #expect(snapshot.aggregateSessions(hosts: row.hosts) == row.expected, "\(row.name)")
    }

    struct SessionRow {
        var name: String
        var threads = T3ThreadReading.threads([])
        var workflows: [T3WorkflowRunSummary]?
        var expected: T3HostSessionState
    }

    static let sessionRows = [
        SessionRow(name: "Idle", expected: .count(0)),
        SessionRow(
            name: "Only active thread statuses count",
            threads: .threads(["preparing", "starting", "running", "completed", "waiting"].map {
                T3ThreadSummary(threadId: $0, status: $0)
            }),
            expected: .count(3)
        ),
        SessionRow(
            name: "Agent steps count in running, waiting and paused runs",
            workflows: ["running", "waiting", "paused", "completed"].map {
                T3WorkflowRunSummary(runId: $0, status: $0, steps: [
                    T3WorkflowStepSummary(name: "agent"),
                    T3WorkflowStepSummary(name: "step", kind: "step"),
                    T3WorkflowStepSummary(name: "done", status: "completed"),
                ])
            },
            expected: .count(3)
        ),
        SessionRow(
            name: "A listed thread and its step count once",
            threads: .threads([T3ThreadSummary(threadId: "t", status: "running")]),
            workflows: [T3WorkflowRunSummary(runId: "r", status: "waiting", steps: [
                T3WorkflowStepSummary(name: "one", threadId: "t", environmentId: "e"),
                T3WorkflowStepSummary(name: "two", threadId: "u"),
                T3WorkflowStepSummary(name: "elsewhere", threadId: "v", environmentId: "f"),
            ])],
            expected: .count(2)
        ),
        SessionRow(
            name: "Unbound steps are keyed by run, name and attempts",
            workflows: ["r", "r", "q"].map {
                T3WorkflowRunSummary(runId: $0, status: "running", steps: [
                    T3WorkflowStepSummary(name: "one"),
                    T3WorkflowStepSummary(name: "one", attempts: 2),
                ])
            },
            expected: .count(4)
        ),
        SessionRow(name: "Unreachable", threads: .unavailable, expected: .unavailable),
        SessionRow(
            name: "Unreachable with running steps",
            threads: .unavailable,
            workflows: [T3WorkflowRunSummary(
                runId: "r", status: "running", steps: [T3WorkflowStepSummary(name: "one")]
            )],
            expected: .unavailable
        ),
    ]

    @Test(arguments: sessionRows)
    func sessionCounts(row: SessionRow) {
        let info = T3EnvironmentInfo(id: "e", label: "studio")
        let snapshot = T3FleetSnapshot(servers: [T3ServerReading(
            serverID: "s", environmentID: "e",
            environments: [T3EnvironmentReading(info: info, threads: row.threads)],
            workflows: row.workflows
        )])
        let states = snapshot.aggregateSessions(hosts: [HostTelemetry(id: "studio")])
        #expect(states == ["studio": row.expected], "\(row.name)")
    }
}

extension T3DecisionTests {
    struct ServerRow {
        var name: String
        var servers: [T3ServerReading]
        var expected: [String: T3HostSessionState]
    }

    static func server(
        _ id: String, environmentID: String = "e", linked: [String] = [],
        workflows: [T3WorkflowRunSummary]? = nil, failure: T3Error? = nil
    ) -> T3ServerReading {
        let running = T3ThreadReading.threads([T3ThreadSummary(threadId: "t", status: "running")])
        let own = T3EnvironmentReading(
            info: T3EnvironmentInfo(id: environmentID, label: environmentID),
            threads: failure == nil ? running : .unavailable
        )
        return T3ServerReading(
            serverID: id, environmentID: environmentID,
            environments: [own] + linked.map {
                T3EnvironmentReading(
                    info: T3EnvironmentInfo(id: $0, label: $0), threads: .unavailable
                )
            },
            workflows: workflows
        )
    }

    static let unboundRun = [T3WorkflowRunSummary(
        runId: "r", status: "running", steps: [T3WorkflowStepSummary(name: "one")]
    )]

    static let serverRows = [
        ServerRow(
            name: "An unbound step seen from two servers counts once",
            servers: [server("a", workflows: unboundRun), server("b", workflows: unboundRun)],
            expected: ["e": .count(2)]
        ),
        ServerRow(
            name: "A failed server blanks an environment that another server reads",
            servers: [server("a", workflows: unboundRun), server("b", failure: .unreachable)],
            expected: ["e": .unavailable]
        ),
        ServerRow(
            name: "An expired link on a healthy server keeps a directly connected host",
            servers: [server("a", linked: ["f"]),
                      server("b", environmentID: "f", workflows: unboundRun)],
            expected: ["e": .count(1), "f": .count(2)]
        ),
    ]

    @Test(arguments: serverRows)
    func serverPrecedence(row: ServerRow) {
        let snapshot = T3FleetSnapshot(servers: row.servers)
        let states = snapshot.aggregateSessions(hosts: ["e", "f"].map { HostTelemetry(id: $0) })
        #expect(states == row.expected, "\(row.name)")
    }

    @Test(arguments: [
        ("https://t3/authorize", "https://t3/authorize?state=a%2Bb%2F%26%3D%20c"),
        ("https://t3/authorize?x=1", "https://t3/authorize?x=1&state=a%2Bb%2F%26%3D%20c"),
    ])
    func authorizationQuery(endpoint: String, expected: String) throws {
        let url = try T3OAuth.authorizationURL(
            #require(URL(string: endpoint)), ["state": "a+b/&= c"]
        )
        #expect(url.absoluteString == expected)
    }

    @Test(arguments: [
        ([nil], 1), ([1, 2, nil], 3), ([1, 1, nil], nil), ([1, 2, 1, nil], nil),
    ] as [([Int?], Int?)])
    func pagination(cursors: [Int?], expectedPages: Int?) async {
        var page = 0
        let items = try? await T3Pages.collect { (_: Int?) in
            defer { page += 1 }
            return ([page], cursors[page])
        }
        #expect(items?.count == expectedPages)
    }
}

extension T3DecisionTests {
    struct WorkflowRow {
        let updatedAt: String?
        let previous: String?
        let detail: String?
        let kinds: [String]
        let expected: Bool
    }

    @Test(arguments: [
        WorkflowRow(updatedAt: nil, previous: nil, detail: "w1", kinds: [], expected: true),
        WorkflowRow(
            updatedAt: "b",
            previous: "w1",
            detail: "w2",
            kinds: ["agent"],
            expected: false
        ),
        WorkflowRow(updatedAt: "a", previous: "w1", detail: "w2", kinds: ["wait"], expected: false),
        WorkflowRow(updatedAt: "a", previous: "w1", detail: "w1", kinds: ["wait"], expected: true),
        WorkflowRow(updatedAt: "a", previous: "w1", detail: "s2", kinds: ["wait"], expected: true),
        WorkflowRow(updatedAt: "a", previous: "w1", detail: "w2", kinds: ["agent"], expected: true),
        WorkflowRow(
            updatedAt: "a",
            previous: "w1",
            detail: "w2",
            kinds: ["wait", "sleep"],
            expected: true
        ),
        WorkflowRow(updatedAt: "a", previous: "w1", detail: "w2", kinds: [], expected: true),
        WorkflowRow(updatedAt: "a", previous: nil, detail: "w2", kinds: ["wait"], expected: true),
        WorkflowRow(updatedAt: "a", previous: "w1", detail: nil, kinds: ["wait"], expected: true),
    ])
    func workflowRead(row: WorkflowRow) {
        let old = row.updatedAt.map { T3ListedRun(runId: "r", updatedAt: $0, detail: row.previous) }
        let entry = T3ListedRun(runId: "r", updatedAt: "b", detail: row.detail)
        let steps = row.kinds.map { T3WorkflowStepSummary(name: "step", kind: $0) }
        #expect(entry.requiresRead(after: old, running: steps) == row.expected)
    }

    @Test(arguments: [
        ("data: {\"id\":7}\n\n", " {\"id\":7}\n"),
        ("event: message\r\ndata: {\"id\":7}\r\n\r\n", " {\"id\":7}\n"),
        ("data: {\"method\":\"m\"}\n\ndata: {\"id\":7}\n\n", " {\"id\":7}\n"),
        ("data: {\ndata: \"id\":7}\n\n", " {\n \"id\":7}\n"),
        ("data: {\"id\":7,\"a\":\"b\u{2028}c\u{85}d\"}\n\n",
         " {\"id\":7,\"a\":\"b\u{2028}c\u{85}d\"}\n"),
        ("data: {\"id\":8}\n\n", nil),
    ] as [(String, String?)])
    func eventStream(body: String, expected: String?) {
        let event = try? T3MCPClient.event(answering: 7, in: Data(body.utf8))
        #expect(event == expected.map { Data($0.utf8) })
    }
}
