import Foundation

public actor DiscoveryService {
    public static let localURL = URL(string: "http://127.0.0.1:19999")!

    public static func discoverySession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 5
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }

    private let client: NetdataClient
    private let bridge: BloodCoreBridge

    nonisolated var probeSession: URLSession {
        client.session
    }

    public init(
        client: NetdataClient = .init(session: DiscoveryService.discoverySession()),
        bridge: BloodCoreBridge = .init()
    ) {
        self.client = client
        self.bridge = bridge
    }

    public nonisolated func discover() async throws -> [DiscoveryCandidate] {
        async let local = probeLocal()
        async let tailscale = probeTailscale()
        return try await rank([local].compactMap(\.self) + tailscale.candidates)
    }

    public nonisolated func probeLocal() async -> DiscoveryCandidate? {
        await probe([Self.localURL]).first
    }

    public nonisolated func probeTailscale() async -> TailscaleProbeResult {
        await probeTailscale { _ in }
    }

    public nonisolated func probeTailscale(
        onCandidate: @escaping @Sendable (DiscoveryCandidate) async -> Void
    ) async -> TailscaleProbeResult {
        guard let peers = await readTailscalePeers() else {
            return TailscaleProbeResult(candidates: [], isAvailable: false)
        }
        let urls = peers.filter(\.isOnline).flatMap { peer -> [URL] in
            guard let host = peer.dnsName ?? peer.ipAddress else { return [] }
            return ["https://\(host):19998", "http://\(host):19999"].compactMap(URL.init)
        }
        return await TailscaleProbeResult(
            candidates: collectProbe(Set(urls), onCandidate: onCandidate),
            isAvailable: true
        )
    }

    public nonisolated func probe(_ urls: Set<URL>) async -> [DiscoveryCandidate] {
        await collectProbe(urls) { _ in }
    }

    public nonisolated func probe(
        _ urls: Set<URL>,
        onCandidate: @Sendable (DiscoveryCandidate) async -> Void
    ) async {
        _ = await collectProbe(urls, onCandidate: onCandidate)
    }

    private nonisolated func collectProbe(
        _ urls: Set<URL>,
        onCandidate: @Sendable (DiscoveryCandidate) async -> Void
    ) async -> [DiscoveryCandidate] {
        await withTaskGroup(of: DiscoveryCandidate?.self) { group in
            for url in urls {
                group.addTask {
                    guard let summary = try? await self.client.nodeSummary(at: url),
                          !summary.discoveredHosts.isEmpty else { return nil }
                    return DiscoveryCandidate(baseURL: url, summary: summary)
                }
            }
            var candidates: [DiscoveryCandidate] = []
            for await case let candidate? in group {
                guard !Task.isCancelled else { break }
                candidates.append(candidate)
                await onCandidate(candidate)
            }
            return candidates
        }
    }

    public nonisolated func rank(_ candidates: [DiscoveryCandidate]) throws
        -> [DiscoveryCandidate]
    {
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

    public nonisolated func tailscalePeers() async -> [TailscalePeer] {
        await readTailscalePeers() ?? []
    }

    private nonisolated func readTailscalePeers() async -> [TailscalePeer]? {
        guard !Task.isCancelled else { return nil }
        let paths = [
            "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
            "/opt/homebrew/bin/tailscale",
            "/usr/local/bin/tailscale",
            "/usr/bin/tailscale",
        ]
        guard let executable = paths.first(where: { FileManager.default.isExecutableFile(
            atPath: $0
        ) }) else { return nil }
        guard let data = await runTailscaleStatus(at: executable),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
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

    private nonisolated func runTailscaleStatus(at executable: String) async -> Data? {
        let cancellation = ProcessCancellation()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: executable)
                    process.arguments = ["status", "--json"]
                    let pipe = Pipe()
                    process.standardOutput = pipe
                    process.standardError = FileHandle.nullDevice
                    guard cancellation.start(process) else {
                        continuation.resume(returning: nil)
                        return
                    }
                    let data = try? pipe.fileHandleForReading.readToEnd()
                    try? pipe.fileHandleForReading.close()
                    process.waitUntilExit()
                    cancellation.finish()
                    guard process.terminationStatus == 0, !cancellation.isCancelled else {
                        continuation.resume(returning: nil)
                        return
                    }
                    continuation.resume(returning: data)
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    private nonisolated func decodePeers(_ value: [String: Any]) -> [TailscalePeer] {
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

private final class ProcessCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func start(_ process: Process) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !cancelled else { return false }
        self.process = process
        do {
            try process.run()
            return true
        } catch {
            self.process = nil
            return false
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let running = process
        process = nil
        lock.unlock()
        if let running, running.isRunning {
            running.terminate()
        }
    }

    func finish() {
        lock.lock()
        process = nil
        lock.unlock()
    }
}

public struct TailscaleProbeResult: Sendable {
    public var candidates: [DiscoveryCandidate]
    public var isAvailable: Bool
}

private enum DiscoveryError: LocalizedError {
    case invalidRanking

    var errorDescription: String? {
        "Discovery ranking returned invalid data."
    }
}
