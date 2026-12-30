import Foundation
@testable import PressuremonKit
import Testing

struct PressuremonTests {
    private func fixture() throws -> Data {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/fleet-envelope.json")
        return try Data(contentsOf: url)
    }

    private func snapshot() throws -> FleetSnapshot {
        let output = try #require(
            try JSONSerialization
                .jsonObject(with: BloodCoreBridge().ingestFleet(fixture())) as? [String: Any]
        )
        let hosts = try JSONDecoder().decode(
            [HostTelemetry].self,
            from: JSONSerialization.data(withJSONObject: output["hosts"]!)
        )
        let history = try JSONDecoder().decode(
            [String: [Double]].self,
            from: JSONSerialization.data(withJSONObject: output["history"]!)
        )
        return FleetSnapshot(hosts: hosts, history: history)
    }

    @Test func fixtureCoversAlertsOptionalCPUStaleAndSensors() throws {
        let snapshot = try snapshot()
        let studio = try #require(snapshot.hosts.first { $0.id == "mac-mg" })
        #expect(studio.hardware.productCode == "Mac14,14")
        #expect(studio.sensors.temperatureC == 55.5)
        #expect(studio.sensors.maxTemperatureC == 71.2)
        #expect(studio.sensors.powerW == 42.0)
        #expect(studio.sensors.thermalPressure == "Nominal")
        #expect(studio.alerts.count == 3)
        #expect(studio.alerts.contains { $0.summary == "Root disk above threshold" })
        #expect(studio.alerts.contains { $0.summary == "cryptexd" })

        let missingCPU = try #require(snapshot.hosts.first { $0.id == "nocpu-mg" })
        #expect(missingCPU.cpu.percent == nil)
        #expect(snapshot.history["nocpu-mg"] == [20.0])

        let stale = try #require(snapshot.hosts.first { $0.id == "stale-mg" })
        #expect(stale.status == .stale)
        #expect(stale.status != .offline)

        let server = try #require(snapshot.hosts.first { $0.id == "linux-mg" })
        #expect(server.operatingSystem == .linux)
        #expect(server.sensors.temperatureC == 48.0)
        #expect(server.sensors.powerW == 65.0)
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
            "mg": "mg", "sparkline_json": sparkline, "app_cpu_json": process,
            "app_mem_json": process, "app_uptime_json": process,
        ]
        let drilldown = try BloodCoreBridge().parseDrilldown(
            JSONSerialization.data(withJSONObject: input)
        )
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

    @Test func drilldownCounterexamplesStayOptional() throws {
        let tie: [[String: Any]] = [
            ["base_url": "http://host:19999", "is_parent": true,
             "reachable_host_count": 1, "is_local": false, "hosts": []],
            ["base_url": "https://host:19998", "is_parent": true,
             "reachable_host_count": 1, "is_local": false, "hosts": []],
        ]
        let tieOutput = try BloodCoreBridge()
            .rankDiscovery(JSONSerialization.data(withJSONObject: tie))
        let tieValues = try #require(try JSONSerialization
            .jsonObject(with: tieOutput) as? [[String: Any]])
        #expect(tieValues.first?["base_url"] as? String == "https://host:19998")

        let sparse: [String: Any] = [
            "mg": "mg",
            "sparkline_json": [
                "labels": ["time", "user,mg"],
                "data": [[30, NSNull()], [10, [4, 0, 0]]],
            ],
            "app_cpu_json": [
                "labels": ["app.quiet_cpu_utilization@mg"],
                "data": [[100, 0.01]],
            ],
            "app_mem_json": [:],
            "app_uptime_json": [:],
        ]
        let sparseOutput = try BloodCoreBridge().parseDrilldown(
            JSONSerialization.data(withJSONObject: sparse)
        )
        let sparseResult = try #require(try JSONSerialization
            .jsonObject(with: sparseOutput) as? [String: Any])
        #expect((sparseResult["sparkline"] as? [Double]) == [4])
        let sparseProcess = try #require((sparseResult["processes"] as? [[String: Any]])?.first)
        #expect(sparseProcess["runtimeSeconds"] is NSNull)
        #expect(sparseProcess["runtime"] is NSNull)
        #expect(sparseProcess["cpuPercent"] as? Double == 0.01)
        #expect(sparseProcess["memoryGB"] is NSNull)
    }

    @Test func malformedAndSmallBufferContracts() throws {
        #expect(throws: BloodCoreError.self) { try BloodCoreBridge().ingestFleet(Data(#"{"#.utf8)) }
        let input = Data(#"[]"#.utf8)
        #expect(try BloodCoreBridge().rankDiscovery(input) == input)
    }

    @Test func deepLinksAndUnavailableSensors() throws {
        let base =
            try #require(
                URL(string: "http://user:pass@x11.tailnet:19999/relay/netdata?token=secret")
            )
        #expect(DeepLinks.netdata(base: base, node: "studio 1")?.fragment == "host=studio%201")
        #expect(DeepLinks.netdata(base: base, node: "studio")?.path == "/relay/netdata")
        #expect(DeepLinks.netdata(base: base, node: "studio")?.user == nil)
        #expect(DeepLinks.netdata(base: base, node: "studio")?.password == nil)
        #expect(DeepLinks.netdata(base: base, node: "studio")?.query == nil)
        #expect(DeepLinks.ssh(host: "100.64.0.1")?.absoluteString == "ssh://100.64.0.1")
        #expect(DeepLinks.vnc(host: "fd7a:115c:a1e0::1")?
            .absoluteString == "vnc://[fd7a:115c:a1e0::1]")
        let host = HostTelemetry(id: "bee", sensors: Sensors())
        #expect(host.sensors.temperatureC == nil)
    }

    @Test func onlinePeerWinsAndEmptyDNSIsAbsent() throws {
        var envelope = try JSONSerialization.jsonObject(with: fixture()) as? [String: Any]
        envelope?["tailscale_peers"] = [
            ["host_name": "studio", "dns_name": "", "ip": "100.64.0.2", "is_online": true],
            [
                "host_name": "studio",
                "dns_name": "studio.tailnet",
                "ip": "100.64.0.1",
                "is_online": false,
            ],
        ]
        let output = try BloodCoreBridge().ingestFleet(
            JSONSerialization.data(withJSONObject: #require(envelope))
        )
        let hosts = try JSONDecoder().decode(
            [HostTelemetry].self,
            from: JSONSerialization.data(withJSONObject: #require(
                (JSONSerialization.jsonObject(with: output) as? [String: Any])?["hosts"]
            ))
        )
        let studio = try #require(hosts.first { $0.id == "mac-mg" })
        #expect(studio.tailscaleDNS == nil)
        #expect(studio.tailscaleIP == "100.64.0.2")
    }
}
