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
    public static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return URLSession(configuration: configuration)
    }()

    public let session: URLSession
    public let bridge: BloodCoreBridge
    public init(
        session: URLSession = NetdataClient.defaultSession,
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
        let nodes = try Dictionary(
            parseNodes(nodesData).map { ($0.nodeID, $0) }, uniquingKeysWith: { first, _ in first }
        )
        var alertComponents = URLComponents(
            url: parent.appending(path: "api/v2/alerts"),
            resolvingAgainstBaseURL: false
        )!
        alertComponents.queryItems = [
            URLQueryItem(name: "status", value: "raised"),
            URLQueryItem(name: "options", value: "instances"),
        ]
        let alertsData = try await get(alertComponents.url!)
        let contexts = [
            "system.cpu", "system.load", "system.ram", "mem.swap", "disk.space",
            "macos.apple_silicon_temperature", "macos.apple_silicon_power",
            "macos.apple_silicon_thermal_pressure", "system.hw.sensor.temperature.input",
            "system.hw.sensor.power.input",
        ]
        let payloads = try await fetchFleetPayloads(parent: parent, contexts: contexts)
        let envelope = try makeFleetEnvelope(FleetEnvelopeInput(
            parent: parent, nodes: nodesData, payloads: payloads,
            priorHistory: priorHistory, peers: tailscalePeers,
            alerts: alertsData, now: now
        ))
        let normalized = try bridge.ingestFleet(envelope)
        let decoded = try JSONDecoder().decode(IngestOutput.self, from: normalized)
        let hosts = decoded.hosts.map { host in
            var output = attachLinks(host, parent: parent)
            let labels = nodes[host.id]?.labels
            output.hardware.sysVendor = labels?["_hw_sys_vendor"]
            output.hardware.productName = labels?["_hw_product_name"]
            output.hardware.productType = labels?["_hw_product_type"]
            return output
        }
        return FleetSnapshot(hosts: hosts, collectedAt: now, history: decoded.history)
    }

    public func fetchDrilldown(parent: URL, host: HostTelemetry) async throws -> HostDrilldown {
        async let sparklineData = get(dataURL(parent: parent, context: "system.cpu", node: host.id,
                                              groupBy: "dimension", after: -1800, points: 30))
        let sparkline = try await jsonObject(sparklineData)
        let optionalData = try await fetchOptionalDrilldownData(parent: parent, host: host)
        let envelope = try JSONSerialization.data(withJSONObject: [
            "mg": host.id,
            "sparkline_json": sparkline,
            "app_cpu_json": jsonObject(optionalData[0]),
            "app_mem_json": jsonObject(optionalData[1]),
            "app_uptime_json": jsonObject(optionalData[2]),
        ])
        let normalized = try bridge.parseDrilldown(envelope)
        let drilldown = try JSONDecoder().decode(DrilldownOutput.self, from: normalized)
        return HostDrilldown(sparkline: Sparkline(values: drilldown.sparkline, response: sparkline),
                             processes: drilldown.processes)
    }

    public func nodeSummary(at url: URL) async throws -> NodeSummary {
        let data = try await get(url.appending(path: "api/v2/nodes"))
        let nodes = try parseNodes(data)
        let parent = nodes.first { $0.labels["_is_parent"] == "true" }
        let server = parent ?? nodes.first { $0.isServer(at: url) }
            ?? (nodes.count == 1 ? nodes.first : nil)
        return NodeSummary(isParent: parent != nil,
                           reachableHostCount: nodes.filter { $0.state == "reachable" }.count,
                           hosts: nodes.map(\.nodeName),
                           discoveredHosts: nodes.map(DiscoveredHost.init).sorted {
                               ($0.status.sortOrder, $0.nodeName)
                                   < ($1.status.sortOrder, $1.nodeName)
                           },
                           serverHost: server.map(DiscoveredHost.init))
    }

    private func attachLinks(_ host: HostTelemetry, parent: URL) -> HostTelemetry {
        var output = host
        let endpoint = [host.tailscaleDNS, host.tailscaleIP]
            .compactMap { $0?.isEmpty == false ? $0 : nil }.first ?? host.nodeName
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
                "is_online": $0.isOnline,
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

    public struct NodeSummary: Sendable {
        public var isParent: Bool
        public var reachableHostCount: Int
        public var hosts: [String]
        public var discoveredHosts: [DiscoveredHost]
        public var serverHost: DiscoveredHost?
    }

    private struct NodesEnvelope: Decodable { var nodes: [NodeRecord] }
    private struct IngestOutput: Decodable {
        var hosts: [HostTelemetry]; var history: [String: [Double]]
    }

    private struct DrilldownOutput: Decodable {
        var sparkline: [Double]; var processes: [HostProcess]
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

private extension NetdataClient {
    func fetchFleetPayloads(parent: URL, contexts: [String]) async throws -> [String: Data] {
        try await withThrowingTaskGroup(of: (String, Data?).self,
                                        returning: [String: Data].self)
        { group in
            for context in contexts {
                group.addTask {
                    let after = context.hasPrefix("macos.") || context.hasPrefix("system.hw.")
                        ? -60 : -30
                    let requestURL = dataURL(
                        parent: parent,
                        context: context,
                        groupBy: context == "system.hw.sensor.temperature.input"
                            ? "node,instance" : "node,dimension",
                        after: after,
                        scopeInstances: context == "disk.space" ? "disk_space./" : nil
                    )
                    let data = if context.hasPrefix("macos.") || context.hasPrefix("system.hw.") {
                        try await getOptional(requestURL)
                    } else {
                        try await get(requestURL)
                    }
                    return (context, data)
                }
            }
            var output: [String: Data] = [:]
            for try await (context, data) in group {
                if let data {
                    output[context] = data
                }
            }
            return output
        }
    }

    func fetchOptionalDrilldownData(parent: URL, host: HostTelemetry) async throws -> [Data] {
        async let cpuResult = requestResult(dataURL(
            parent: parent, context: "app.cpu_utilization", node: host.id,
            groupBy: "instance", after: -30, points: 1
        ))
        async let memoryResult = requestResult(dataURL(
            parent: parent, context: "app.mem_usage", node: host.id,
            groupBy: "instance", after: -30, points: 1
        ))
        async let uptimeResult = requestResult(dataURL(
            parent: parent, context: "app.uptime", node: host.id,
            groupBy: "instance", after: -30, points: 1
        ))
        let (cpu, memory, uptime) = await (cpuResult, memoryResult, uptimeResult)
        let results = [cpu, memory, uptime]
        if results.allSatisfy({
            if case .failure = $0 {
                true
            } else {
                false
            }
        }), let error = results.compactMap({ result -> Error? in
            guard case let .failure(error) = result, !isNotFound(error) else { return nil }
            return error
        }).first {
            throw error
        }
        let empty = Data("{}".utf8)
        return [(try? cpu.get()) ?? empty, (try? memory.get()) ?? empty,
                (try? uptime.get()) ?? empty]
    }

    func get(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
        request.setValue("gzip", forHTTPHeaderField: "Accept-Encoding")
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        guard 200 ..< 300 ~= response.statusCode else {
            throw NetdataHTTPError(statusCode: response.statusCode)
        }
        return data
    }

    func getOptional(_ url: URL) async throws -> Data? {
        do {
            return try await get(url)
        } catch let error as NetdataHTTPError where error.statusCode == 404 {
            return nil
        }
    }

    func requestResult(_ url: URL) async -> Result<Data, Error> {
        do {
            return try await .success(get(url))
        } catch {
            return .failure(error)
        }
    }

    func isNotFound(_ error: Error) -> Bool {
        (error as? NetdataHTTPError)?.statusCode == 404
    }

    func dataURL(
        parent: URL,
        context: String,
        node: String? = nil,
        groupBy: String = "node,dimension",
        after: Int,
        points: Int = 1,
        scopeInstances: String? = nil
    ) -> URL {
        var components = URLComponents(
            url: parent.appending(path: "api/v2/data"), resolvingAgainstBaseURL: false
        )!
        var query = [
            URLQueryItem(name: "scope_nodes", value: node ?? "*"),
            URLQueryItem(name: "scope_contexts", value: context),
            URLQueryItem(name: "group_by", value: groupBy),
            URLQueryItem(name: "after", value: "\(after)"),
            URLQueryItem(name: "points", value: "\(points)"),
            URLQueryItem(name: "format", value: "json2"),
            URLQueryItem(name: "options", value: "unaligned"),
        ]
        if let scopeInstances {
            query.append(URLQueryItem(name: "scope_instances", value: scopeInstances))
        }
        components.queryItems = query
        return components.url!
    }
}

private extension Sparkline {
    init(values: [Double], response: [String: Any]) {
        let chart = response["result"] as? [String: Any] ?? response
        let labels = chart["labels"] as? [String] ?? []
        let rows = chart["data"] as? [[Any]] ?? []
        let timestamps = rows.filter { row in
            row.indices.dropFirst().contains { index in
                let isTime = labels.indices.contains(index) && labels[index] == "time"
                let sample = (row[index] as? [Any])?.first ?? row[index]
                return !isTime && sample is NSNumber
            }
        }
        .map { ($0.first as? NSNumber)?.doubleValue ?? 0 }
        .sorted()
        let view = response["view"] as? [String: Any]
        let end = (view?["before"] as? NSNumber)?.doubleValue ?? timestamps.last
        let start = (view?["after"] as? NSNumber)?.doubleValue ?? end.map { $0 - 1800 }
        self.init(values: values, timestamps: timestamps, windowStart: start, windowEnd: end)
    }
}

private struct NetdataHTTPError: Error {
    let statusCode: Int
}
