import Foundation

public struct TailscalePeer: Codable, Sendable, Equatable {
    public var hostName: String
    public var dnsName: String?
    public var ipAddress: String?
    public var isOnline: Bool
    public init(hostName: String, dnsName: String? = nil, ipAddress: String? = nil,
                isOnline: Bool = true)
    {
        self.hostName = hostName
        self.dnsName = dnsName
        self.ipAddress = ipAddress
        self.isOnline = isOnline
    }
}

private struct NodeRecord: Decodable, Sendable {
    var nodeID: String
    var nodeName: String
    var state: String
    var labels: [String: String] = [:]
    enum CodingKeys: String,
        CodingKey { case nodeID = "mg"; case nodeName = "nm"; case state; case labels }
}

private struct FleetEnvelopeInput {
    var parent: URL
    var nodes: Data
    var payloads: [String: Data]
    var priorHistory: [String: [Double]]
    var peers: [TailscalePeer]
    var alerts: Data
    var now: Date
}

public struct NetdataClient: Sendable {
    public let session: URLSession
    public let bridge: BloodCoreBridge
    public init(
        session: URLSession = .shared,
        bridge: BloodCoreBridge = .init()
    ) {
        self.session = session
        self.bridge = bridge
    }

    public func fetchFleet(parent: URL, priorHistory: [String: [Double]] = [:],
                           tailscalePeers: [TailscalePeer] = [],
                           now: Date = .now) async throws -> FleetSnapshot
    {
        let nodesData = try await get(parent.appending(path: "api/v2/nodes"))
        _ = try parseNodes(nodesData)
        let contexts = [
            "system.cpu", "system.load", "system.ram", "mem.swap", "disk.space",
            "macos.apple_silicon_temperature", "macos.apple_silicon_power",
            "macos.apple_silicon_thermal_pressure", "system.hw.sensor.temperature.input",
            "system.hw.sensor.power.input",
        ]
        let payloads = await withTaskGroup(
            of: (String, Data?).self,
            returning: [String: Data].self
        ) { group in
            group.addTask {
                var components = URLComponents(
                    url: parent.appending(path: "api/v2/alerts"),
                    resolvingAgainstBaseURL: false
                )!
                components.queryItems = [
                    URLQueryItem(name: "status", value: "raised"),
                    URLQueryItem(name: "options", value: "instances"),
                ]
                return await ("alerts", try? get(components.url!))
            }
            for context in contexts {
                group.addTask {
                    let after = context.hasPrefix("macos.") || context
                        .hasPrefix("system.hw.") ? -60 : -30
                    return await (
                        context,
                        try? get(dataURL(parent: parent, context: context, after: after,
                                         scopeInstances: context == "disk.space" ?
                                             "disk_space./" : nil))
                    )
                }
            }
            var output: [String: Data] = [:]
            for await (context, data) in group where data != nil {
                output[context] = data
            }
            return output
        }
        let envelope = try makeFleetEnvelope(FleetEnvelopeInput(
            parent: parent, nodes: nodesData, payloads: payloads,
            priorHistory: priorHistory, peers: tailscalePeers,
            alerts: payloads["alerts"] ?? Data("{}".utf8), now: now
        ))
        let normalized = try bridge.ingestFleet(envelope)
        let decoded = try JSONDecoder().decode(IngestOutput.self, from: normalized)
        let hosts = decoded.hosts.map { attachLinks($0, parent: parent) }
        return FleetSnapshot(hosts: hosts, collectedAt: now, history: decoded.history)
    }

    public func fetchDrilldown(parent: URL, host: HostTelemetry) async throws -> HostTelemetry {
        let requests = await withTaskGroup(
            of: (String, Data?).self,
            returning: [String: Data].self
        ) { group in
            group.addTask { await (
                "sparkline",
                try? get(dataURL(parent: parent, context: "system.cpu", node: host.nodeName,
                                 groupBy: "dimension", after: -1800,
                                 points: 30))
            ) }
            for name in ["app.cpu_utilization", "app.mem_usage", "app.uptime"] {
                group.addTask { await (
                    name,
                    try? get(dataURL(parent: parent, context: name, node: host.nodeName,
                                     groupBy: "instance", after: -30,
                                     points: 1))
                ) }
            }
            var output: [String: Data] = [:]
            for await (name, data) in group where data != nil {
                output[name] = data
            }
            return output
        }
        let envelope = try JSONSerialization.data(withJSONObject: [
            "mg": host.id,
            "sparkline_json": jsonObject(requests["sparkline"] ?? Data("{}".utf8)),
            "app_cpu_json": jsonObject(requests["app.cpu_utilization"] ?? Data("{}".utf8)),
            "app_mem_json": jsonObject(requests["app.mem_usage"] ?? Data("{}".utf8)),
            "app_uptime_json": jsonObject(requests["app.uptime"] ?? Data("{}".utf8)),
        ])
        let normalized = try bridge.parseDrilldown(envelope)
        let drilldown = try JSONDecoder().decode(DrilldownOutput.self, from: normalized)
        var updated = host
        updated.sparkline = Sparkline(values: drilldown.sparkline)
        updated.processes = drilldown.processes
        return updated
    }

    public func nodeSummary(at url: URL) async throws -> NodeSummary {
        let data = try await get(url.appending(path: "api/v2/nodes"))
        let nodes = try parseNodes(data)
        return NodeSummary(isParent: nodes.contains { $0.labels["_is_parent"] == "true" },
                           reachableHostCount: nodes.filter { $0.state == "reachable" }.count,
                           hosts: nodes.filter { $0.state == "reachable" }.map(\.nodeName))
    }

    public func checkReachability(_ url: URL) async -> Bool {
        do {
            _ = try await get(url.appending(path: "api/v2/nodes"))
            return true
        } catch { return false }
    }

    private func attachLinks(_ host: HostTelemetry, parent: URL) -> HostTelemetry {
        var output = host
        let endpoint = host.tailscaleDNS ?? host.tailscaleIP ?? host.nodeName
        output.links = DeepLinkSet(
            netdata: DeepLinks.netdata(base: parent, node: host.nodeName),
            ssh: DeepLinks.ssh(host: endpoint),
            vnc: host.operatingSystem == .macOS ? DeepLinks.vnc(host: endpoint) : nil
        )
        return output
    }

    private func makeFleetEnvelope(_ input: FleetEnvelopeInput) throws -> Data {
        let parent = input.parent
        let nodes = input.nodes
        let payloads = input.payloads
        let priorHistory = input.priorHistory
        let peers = input.peers
        let alerts = input.alerts
        let now = input.now
        var object: [String: Any] = try [
            "parent_url": parent.absoluteString,
            "now_epoch": now.timeIntervalSince1970,
            "nodes_json": jsonObject(nodes),
            "prior_history": priorHistory,
            "tailscale_peers": peers.map { [
                "host_name": $0.hostName,
                "dns_name": $0.dnsName as Any,
                "ip": $0.ipAddress as Any,
            ] },
        ]
        object["alerts_json"] = try jsonObject(alerts)
        let keys = [
            "cpu",
            "load",
            "ram",
            "swap",
            "disk",
            "mac_temp",
            "mac_power",
            "mac_thermal",
            "linux_temp",
            "linux_power",
        ]
        let contexts = [
            "system.cpu",
            "system.load",
            "system.ram",
            "mem.swap",
            "disk.space",
            "macos.apple_silicon_temperature",
            "macos.apple_silicon_power",
            "macos.apple_silicon_thermal_pressure",
            "system.hw.sensor.temperature.input",
            "system.hw.sensor.power.input",
        ]
        for (key, context) in zip(keys, contexts) {
            object["\(key)_json"] = try jsonObject(payloads[context] ?? Data("{}".utf8))
        }
        return try JSONSerialization.data(withJSONObject: object)
    }

    private func get(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue("gzip", forHTTPHeaderField: "Accept-Encoding")
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse, 200 ..< 300 ~= response.statusCode else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    private func dataURL(
        parent: URL,
        context: String,
        node: String? = nil,
        groupBy: String = "node,dimension",
        after: Int,
        points: Int = 1,
        scopeInstances: String? = nil
    ) -> URL {
        var components = URLComponents(
            url: parent.appending(path: "api/v2/data"),
            resolvingAgainstBaseURL: false
        )!
        var query = [
            URLQueryItem(name: "scope_nodes", value: node ?? "*"),
            URLQueryItem(name: "scope_contexts", value: context),
            URLQueryItem(name: "group_by", value: groupBy),
            URLQueryItem(name: "after", value: "\(after)"),
            URLQueryItem(name: "points", value: "\(points)"),
            URLQueryItem(name: "format", value: "json2"),
        ]
        if let scopeInstances {
            query.append(URLQueryItem(
                name: "scope_instances",
                value: scopeInstances
            ))
        }
        components.queryItems = query
        return components.url!
    }

    public struct NodeSummary: Sendable {
        public var isParent: Bool
        public var reachableHostCount: Int
        public var hosts: [String]
    }

    private struct NodesEnvelope: Decodable { var nodes: [NodeRecord] }
    private struct IngestOutput: Decodable {
        var hosts: [HostTelemetry]; var history: [String: [Double]]
    }

    private struct DrilldownOutput: Decodable {
        var sparkline: [Double]; var processes: [ProcessInfo]
    }

    private func parseNodes(_ data: Data) throws -> [NodeRecord] {
        try JSONDecoder().decode(NodesEnvelope.self, from: data).nodes
    }

    private func jsonObject(_ data: Data) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw BloodCoreError.malformed
        }
        return object
    }
}
