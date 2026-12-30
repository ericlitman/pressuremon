import Foundation
@testable import PressuremonKit
import Testing

struct PressuremonTests {
    @Test func bridgeTransformsLiveShapedFleetEnvelope() throws {
        let fixture =
            try Data(
                contentsOf: URL(
                    fileURLWithPath:
                    "/Users/ericlitman/.cache/agent-scratch/PMON-1/live-netdata-schemas.json"
                )
            )
        let source = try #require(try JSONSerialization.jsonObject(with: fixture) as? [String: Any])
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
        let sourceKeys = [
            "cpu",
            "load",
            "ram",
            "swap",
            "disk",
            "mac_temp",
            "mac_power",
            "mac_therm",
            "linux_temp",
            "linux_power",
        ]
        var envelope: [String: Any] = [
            "nodes_json": source["nodes"] as Any,
            "now_epoch": Date().timeIntervalSince1970,
            "prior_history": [:] as [String: [Double]],
            "tailscale_peers": [[
                "host_name": "pro14",
                "dns_name": "pro14.tailnet",
                "ip": "100.64.0.1",
            ]],
        ]
        for (key, sourceKey) in zip(keys, sourceKeys) {
            envelope["\(key)_json"] = source[sourceKey] as Any
        }
        let output = try BloodCoreBridge()
            .ingestFleet(JSONSerialization.data(withJSONObject: envelope))
        let object = try #require(try JSONSerialization.jsonObject(with: output) as? [String: Any])

        let hosts = try #require(object["hosts"] as? [[String: Any]])
        #expect(hosts.count >= 2)
        let mac = try #require(hosts.first(where: {
            (($0["sensors"] as? [String: Any])?["temperatureC"] as? Double) ?? 0 > 0
        }))
        #expect(mac["formFactor"] is String)
        #expect(((mac["sensors"] as? [String: Any])?["temperatureC"] as? Double) ?? 0 > 0)
        #expect(((mac["sensors"] as? [String: Any])?["powerW"] as? Double) ?? 0 > 0)
        #expect(((mac["cpu"] as? [String: Any])?["percent"] as? Double) ?? 0 >= 0)
    }

    @Test func drilldownAndDiscoveryUseNormalizedTransforms() throws {
        let sparkline: [String: Any] = [
            "labels": ["time", "user,mg", "system,mg"],
            "data": [[30, [20, 0, 0], [10, 0, 0]], [10, [4, 0, 0], [6, 0, 0]]],
        ]
        let process: [String: Any] = [
            "labels": [
                "app.WindowServer_cpu_utilization@mg",
                "app.WindowServer_mem_usage@mg",
                "app.WindowServer_uptime@mg",
            ],
            "data": [[100, [4, 0, 0], [512, 0, 0], [3600, 0, 0]]],
        ]
        let input: [String: Any] = [
            "mg": "mg",
            "sparkline_json": sparkline,
            "app_cpu_json": process,
            "app_mem_json": process,
            "app_uptime_json": process,
        ]
        let drilldown = try BloodCoreBridge()
            .parseDrilldown(JSONSerialization.data(withJSONObject: input))
        let result = try #require(try JSONSerialization
            .jsonObject(with: drilldown) as? [String: Any])
        #expect((result["sparkline"] as? [Double]) == [10, 30])
        #expect((result["processes"] as? [[String: Any]])?.first?["runtime"] as? String == "1h 0m")

        let candidates: [[String: Any]] = [
            [
                "base_url": "http://z",
                "is_parent": false,
                "reachable_host_count": 20,
                "is_local": true,
                "hosts": [],
            ],
            [
                "base_url": "http://a",
                "is_parent": true,
                "reachable_host_count": 1,
                "is_local": false,
                "hosts": [],
            ],
        ]
        let ranked = try BloodCoreBridge()
            .rankDiscovery(JSONSerialization.data(withJSONObject: candidates))
        let values = try #require(try JSONSerialization
            .jsonObject(with: ranked) as? [[String: Any]])
        #expect(values.first?["base_url"] as? String == "http://a")
    }

    @Test func malformedAndSmallBufferContracts() throws {
        let malformed = Data(#"{"#.utf8)
        #expect(throws: BloodCoreError.self) { try BloodCoreBridge().ingestFleet(malformed) }
        let input = Data(#"[]"#.utf8)
        let output = try BloodCoreBridge().rankDiscovery(input)
        #expect(output == input)
    }

    @Test func runtimeFormattingAndDeepLinks() throws {
        #expect(ProcessInfo.formatRuntime(3) == "3s")
        #expect(ProcessInfo.formatRuntime(1140) == "19m")
        #expect(ProcessInfo.formatRuntime(118_920) == "1d 9h")
        let base = try #require(URL(string: "http://x11.tailnet:19999"))
        #expect(DeepLinks.netdata(base: base, node: "studio 1")?.fragment == "host=studio%201")
        #expect(DeepLinks.ssh(host: "100.64.0.1")?.absoluteString == "ssh://100.64.0.1")
        #expect(DeepLinks.vnc(host: "fd7a:115c:a1e0::1")?
            .absoluteString == "vnc://[fd7a:115c:a1e0::1]")
    }

    @Test func modelsPreserveUnavailableSensors() {
        let host = HostTelemetry(id: "bee", sensors: Sensors())
        #expect(host.sensors.temperatureC == nil)
        #expect(host.sensors.swapGB == nil)
    }
}

extension PressuremonTests {
    @Test func liveNetdataFleetAndDrilldown() async throws {
        let client = NetdataClient(timeout: .seconds(2))
        let parent = try #require(URL(string: "http://127.0.0.1:19999/"))
        let snapshot = try await client.fetchFleet(parent: parent, now: .now)
        #expect(snapshot.hosts.count == 11)
        let populated = try #require(snapshot.hosts.first(where: { ($0.cpu.percent ?? 0) > 0 }))
        #expect(populated.memory.totalGB ?? 0 > 0)
        #expect(populated.disk.totalGB ?? 0 > 0)
        let detail = try await client.fetchDrilldown(parent: parent, host: populated)
        #expect(detail.sparkline.values.count >= 2)
    }
}
