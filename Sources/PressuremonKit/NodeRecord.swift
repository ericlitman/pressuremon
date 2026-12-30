import Foundation
import Network
import SystemConfiguration

struct NodeRecord: Decodable, Sendable {
    var nodeID: String
    var nodeName: String
    var state: String
    var labels: [String: String]
    var operatingSystem: NodeOperatingSystem?

    enum CodingKeys: String, CodingKey {
        case nodeID = "mg"; case nodeName = "nm"; case state; case labels
        case operatingSystem = "os"
    }
}

struct NodeOperatingSystem: Decodable {
    var id: String?
    var name: String?
    enum CodingKeys: String, CodingKey { case id; case name = "nm" }
}

extension NodeRecord {
    var isMac: Bool {
        let identifier = operatingSystem?.id ?? labels["_os_name"] ?? ""
        let name = operatingSystem?.name ?? labels["_os_name"] ?? ""
        return identifier.lowercased().contains("mac") || name.contains("mac")
    }

    func isServer(at url: URL) -> Bool {
        let address = url.isLoopback
            ? SCDynamicStoreCopyLocalHostName(nil) as String? : url.host
        guard let address, IPv4Address(address) == nil, IPv6Address(address) == nil,
              let shortName = address.split(separator: ".").first
        else { return false }
        return nodeName.split(separator: ".").first?.lowercased() == shortName.lowercased()
    }
}

extension HostStatus {
    var sortOrder: Int {
        switch self {
        case .reachable: 0
        case .stale: 1
        case .offline, .unknown: 2
        }
    }
}

extension DiscoveredHost {
    init(_ node: NodeRecord) {
        let labels = node.labels
        let productName = labels["_hw_product_name"]
        self.init(
            id: node.nodeID, nodeName: node.nodeName,
            status: HostStatus(rawValue: node.state) ?? .offline,
            operatingSystem: node.isMac ? .macOS : .linux,
            hardware: HardwareInfo(
                productCode: productName.map(HardwareInfo.appleProductCode),
                chip: labels["_system_cpu_model"],
                cores: labels["_system_cores"].flatMap(Int.init),
                totalMemoryGB: labels["_system_ram_total"].flatMap(Double.init)
                    .map { $0 / 1_073_741_824 },
                sysVendor: labels["_hw_sys_vendor"],
                productName: productName,
                productType: labels["_hw_product_type"]
            )
        )
    }
}

public extension DiscoveryCandidate {
    init(baseURL: URL, summary: NetdataClient.NodeSummary) {
        self.init(baseURL: baseURL, isParent: summary.isParent,
                  reachableHostCount: summary.reachableHostCount, isLocal: baseURL.isLoopback,
                  hosts: summary.hosts, discoveredHosts: summary.discoveredHosts,
                  serverHost: summary.serverHost)
    }

    init(baseURL: URL, snapshot: FleetSnapshot) {
        let discoveredHosts = snapshot.hosts.map { host in
            DiscoveredHost(
                id: host.id,
                nodeName: host.nodeName,
                status: host.status,
                operatingSystem: host.operatingSystem,
                hardware: host.hardware
            )
        }.sorted { ($0.status.sortOrder, $0.nodeName) < ($1.status.sortOrder, $1.nodeName) }
        self.init(
            baseURL: baseURL,
            isParent: false,
            reachableHostCount: discoveredHosts.filter { $0.status == .reachable }.count,
            isLocal: baseURL.isLoopback,
            hosts: discoveredHosts.map(\.nodeName),
            discoveredHosts: discoveredHosts,
            serverHost: nil
        )
    }
}

extension URL {
    var isLoopback: Bool {
        ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host?.lowercased())
    }
}
