import Foundation

public actor DiscoveryService {
    private let client: NetdataClient
    private let bridge: BloodCoreBridge
    private var running = false
    public init(
        client: NetdataClient = .init(),
        bridge: BloodCoreBridge = .init()
    ) {
        self.client = client
        self.bridge = bridge
    }

    public func discover() async throws -> [DiscoveryCandidate] {
        guard !running else { return [] }
        running = true
        defer { running = false }
        let peers = readTailscalePeers()
        let urls: [URL] = ([URL(string: "http://127.0.0.1:19999")!] + peers.filter(\.isOnline)
            .flatMap { peer in
                let host = peer.dnsName ?? peer.ipAddress
                guard let host else { return [] as [URL] }
                return [URL(string: "https://\(host):19998"), URL(string: "http://\(host):19999")]
                    .compactMap(\.self)
            }).compactMap(\.self)
        let candidates = await withTaskGroup(
            of: DiscoveryCandidate?.self,
            returning: [DiscoveryCandidate].self
        ) { group in
            for url in Set(urls) {
                group.addTask {
                    guard let summary = try? await self.client.nodeSummary(at: url)
                    else { return nil }
                    return DiscoveryCandidate(baseURL: url, isParent: summary.isParent,
                                              reachableHostCount: summary.reachableHostCount,
                                              isLocal: url.host == "127.0.0.1",
                                              hosts: summary.hosts)
                }
            }
            var result: [DiscoveryCandidate] = []
            for await candidate in group {
                if let candidate {
                    result.append(candidate)
                }
            }
            return result
        }
        return try rank(candidates)
    }

    private func rank(_ candidates: [DiscoveryCandidate]) throws -> [DiscoveryCandidate] {
        let data = try JSONSerialization.data(withJSONObject: candidates.map {
            ["base_url": $0.baseURL.absoluteString, "is_parent": $0.isParent,
             "reachable_host_count": $0.reachableHostCount, "is_local": $0.isLocal,
             "hosts": $0.hosts]
        })
        let output = try bridge.rankDiscovery(data)
        guard let rows = try JSONSerialization.jsonObject(with: output) as? [[String: Any]]
        else { throw DiscoveryError.invalidRanking }
        guard rows.count == candidates.count else { throw DiscoveryError.invalidRanking }
        let byURL = Dictionary(uniqueKeysWithValues: candidates
            .map { ($0.baseURL.absoluteString, $0) })
        return try rows.map { row in
            guard let urlString = row["base_url"] as? String,
                  let candidate = byURL[urlString] else { throw DiscoveryError.invalidRanking }
            return candidate
        }
    }

    public func tailscalePeers() -> [TailscalePeer] {
        readTailscalePeers()
    }

    private func readTailscalePeers() -> [TailscalePeer] {
        let paths = [
            "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
            "/opt/homebrew/bin/tailscale",
            "/usr/local/bin/tailscale",
            "/usr/bin/tailscale",
        ]
        guard let executable = paths.first(where: { FileManager.default.isExecutableFile(
            atPath: $0
        ) }) else { return [] }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["status", "--json"]
        let pipe = Pipe()
        process.standardOutput = pipe
        do {
            try process.run()
        } catch { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [] }
        var peers: [TailscalePeer] = []
        if let selfPeer = object["Self"] as? [String: Any] {
            peers.append(contentsOf: decodePeers(selfPeer))
        }
        if let values = object["Peer"] as? [String: [String: Any]] {
            for value in values.values {
                peers.append(contentsOf: decodePeers(value))
            }
        }
        return peers.sorted {
            if $0.isOnline != $1.isOnline {
                return $0.isOnline && !$1.isOnline
            }
            let left = $0.dnsName ?? $0.ipAddress ?? $0.hostName
            let right = $1.dnsName ?? $1.ipAddress ?? $1.hostName
            return left == right ? $0.hostName < $1.hostName : left < right
        }
    }

    private func decodePeers(_ value: [String: Any]) -> [TailscalePeer] {
        let host = value["HostName"] as? String ?? ""
        let dns = (value["DNSName"] as? String)?
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let normalizedDNS = dns?.isEmpty == true ? nil : dns
        let ips = value["TailscaleIPs"] as? [String] ?? []
        let online = value["Online"] as? Bool ?? true
        return [TailscalePeer(
            hostName: host,
            dnsName: normalizedDNS,
            ipAddress: ips.first,
            isOnline: online
        )]
    }
}

private enum DiscoveryError: LocalizedError {
    case invalidRanking

    var errorDescription: String? {
        "Discovery ranking returned invalid data."
    }
}
