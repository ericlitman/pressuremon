import Foundation
@testable import PressuremonKit
import Testing

struct RedStateMonitorTests {
    struct Step {
        var time: TimeInterval
        var hosts: [HostTelemetry]
        var hidden: Set<String> = []
        var muted: Set<NotificationKey> = []
        var relaunch = false
        var fetchFails = false
        var deliveryFails = false
        var sends: [String] = []
        var clears: [String] = []
    }

    struct Scenario: CustomTestStringConvertible {
        var name: String
        var startsArmed = true
        var steps: [Step]
        var testDescription: String {
            name
        }
    }

    private static func host(
        _ id: String = "studio", node: String? = nil, status: HostStatus = .reachable,
        cpu: Double? = 10, memory: Double? = 10, disk: Double? = 10, alerts: [String] = [],
        operatingSystem: HostOS = .linux, formFactor: FormFactor = .miniPC,
        hardware: HardwareInfo = .init()
    ) -> HostTelemetry {
        HostTelemetry(
            id: id, nodeName: node, operatingSystem: operatingSystem, formFactor: formFactor,
            hardware: hardware, status: status, cpu: .init(percent: cpu),
            memory: .init(percent: memory), disk: .init(percentUsed: disk),
            alerts: alerts.map {
                HostAlert(name: "alarm", status: $0, summary: "", chart: "chart")
            }
        )
    }

    private static func macBook(
        status: HostStatus = .reachable, disk: Double? = 10
    ) -> HostTelemetry {
        host(status: status, disk: disk, operatingSystem: .macOS,
             hardware: .init(productCode: "Mac15,6"))
    }

    private static func key(
        _ metric: NotificationMetric, _ hostID: String = "studio"
    ) -> NotificationKey {
        NotificationKey(hostID: hostID, metric: metric)
    }

    private static func sustained(
        _ name: String, _ host: HostTelemetry, sends: [String]
    ) -> Scenario {
        Scenario(name: name, steps: [
            Step(time: 0, hosts: [host]), Step(time: 300, hosts: [host], sends: sends),
        ])
    }

    private static let thresholds = [
        sustained("utilization at 89.9", host(cpu: 89.9, memory: 89.9, disk: 89.9), sends: []),
        sustained("utilization at 90.0", host(cpu: 90, memory: 90, disk: 90),
                  sends: ["cpu:studio", "memory:studio", "disk:studio"]),
        sustained("nil metrics", host(cpu: nil, memory: nil, disk: nil), sends: []),
        sustained("warning alert", host(alerts: ["WARNING"]), sends: []),
        sustained("critical alert", host(alerts: ["WARNING", "CRITICAL"]),
                  sends: ["alerts:studio"]),
        sustained("stale with frozen red metrics",
                  host(status: .stale, cpu: 95, memory: 95, disk: 95, alerts: ["CRITICAL"]),
                  sends: ["status:studio"]),
        sustained("offline", host(status: .offline), sends: ["status:studio"]),
        sustained("unknown status", host(status: .unknown, cpu: 95), sends: []),
        sustained("stale MacBook", macBook(status: .stale), sends: []),
        sustained("offline MacBook", macBook(status: .offline), sends: []),
        sustained("reachable MacBook disk", macBook(disk: 94), sends: ["disk:studio"]),
    ]

    private static let windows = [
        Scenario(name: "notifies once at 300 seconds", steps: [
            Step(time: 0, hosts: [host(cpu: 95)]),
            Step(time: 60, hosts: [host(cpu: 95)]),
            Step(time: 299, hosts: [host(cpu: 95)]),
            Step(time: 300, hosts: [host(cpu: 95)], sends: ["cpu:studio"]),
            Step(time: 360, hosts: [host(cpu: 95)]),
        ]),
        Scenario(name: "dip restarts the window", steps: [
            Step(time: 0, hosts: [host(cpu: 95)]),
            Step(time: 200, hosts: [host(cpu: 85)]),
            Step(time: 240, hosts: [host(cpu: 95)]),
            Step(time: 539, hosts: [host(cpu: 95)]),
            Step(time: 540, hosts: [host(cpu: 95)], sends: ["cpu:studio"]),
        ]),
        Scenario(name: "stale to offline shares one window", steps: [
            Step(time: 0, hosts: [host(status: .stale)]),
            Step(time: 200, hosts: [host(status: .offline)]),
            Step(time: 300, hosts: [host(status: .offline)], sends: ["status:studio"]),
            Step(time: 600, hosts: [host(status: .stale)]),
            Step(time: 660, hosts: [host()], clears: ["status:studio"]),
        ]),
        Scenario(name: "re-arms only below 80", steps: [
            Step(time: 0, hosts: [host(disk: 95)]),
            Step(time: 300, hosts: [host(disk: 95)], sends: ["disk:studio"]),
            Step(time: 360, hosts: [host(disk: 85)]),
            Step(time: 420, hosts: [host(disk: 80)]),
            Step(time: 480, hosts: [host(disk: 95)]),
            Step(time: 800, hosts: [host(disk: 95)]),
            Step(time: 860, hosts: [host(disk: 79.9)], clears: ["disk:studio"]),
            Step(time: 900, hosts: [host(disk: 95)]),
            Step(time: 1200, hosts: [host(disk: 95)], sends: ["disk:studio"]),
        ]),
        Scenario(name: "cleared critical alert re-arms", steps: [
            Step(time: 0, hosts: [host(alerts: ["CRITICAL"])]),
            Step(time: 300, hosts: [host(alerts: ["CRITICAL"])], sends: ["alerts:studio"]),
            Step(time: 360, hosts: [host(alerts: ["WARNING"])], clears: ["alerts:studio"]),
            Step(time: 420, hosts: [host(alerts: ["CRITICAL"])]),
            Step(time: 720, hosts: [host(alerts: ["CRITICAL"])], sends: ["alerts:studio"]),
        ]),
        Scenario(name: "unobserved metric resets pending and keeps suppression", steps: [
            Step(time: 0, hosts: [host(cpu: 95)]),
            Step(time: 200, hosts: [host(cpu: nil)]),
            Step(time: 300, hosts: [host(cpu: 95)]),
            Step(time: 600, hosts: [host(cpu: 95)], sends: ["cpu:studio"]),
            Step(time: 660, hosts: [host(status: .stale, cpu: 10)]),
            Step(time: 720, hosts: [host(cpu: 95)]),
            Step(time: 1100, hosts: [host(cpu: 95)]),
        ]),
        Scenario(name: "absent host resets pending and keeps suppression", steps: [
            Step(time: 0, hosts: [host(cpu: 95)]),
            Step(time: 200, hosts: [host("other")]),
            Step(time: 300, hosts: [host(cpu: 95)]),
            Step(time: 600, hosts: [host(cpu: 95)], sends: ["cpu:studio"]),
            Step(time: 660, hosts: [host("other")]),
            Step(time: 720, hosts: [host(cpu: 95)]),
            Step(time: 1100, hosts: [host(cpu: 95)]),
        ]),
    ]

    private static let exclusions = [
        Scenario(name: "hidden by ID or node name", steps: [0, 300].map {
            Step(time: $0, hosts: [host("a", cpu: 95), host("b", node: "node-b", cpu: 95)],
                 hidden: ["a", "node-b"])
        }),
        Scenario(name: "hiding by node name clears a delivered banner", steps: [
            Step(time: 0, hosts: [host(node: "node", cpu: 95)]),
            Step(time: 300, hosts: [host(node: "node", cpu: 95)], sends: ["cpu:studio"]),
            Step(time: 360, hosts: [host(node: "node", cpu: 95)], hidden: ["node"],
                 clears: ["cpu:studio"]),
            Step(time: 420, hosts: [host(node: "node", cpu: 95)]),
            Step(time: 720, hosts: [host(node: "node", cpu: 95)], sends: ["cpu:studio"]),
        ]),
        Scenario(name: "hiding an absent host clears a delivered banner", steps: [
            Step(time: 0, hosts: [host(cpu: 95)]),
            Step(time: 300, hosts: [host(cpu: 95)], sends: ["cpu:studio"]),
            Step(time: 360, hosts: [host("other")], hidden: ["studio"], clears: ["cpu:studio"]),
        ]),
        Scenario(name: "muted metric stays quiet while its sibling notifies", steps: [
            Step(time: 0, hosts: [host(cpu: 95, disk: 95)], muted: [key(.cpu)]),
            Step(time: 300, hosts: [host(cpu: 95, disk: 95)], muted: [key(.cpu)],
                 sends: ["disk:studio"]),
            Step(time: 360, hosts: [host(cpu: 95, disk: 95)]),
            Step(time: 659, hosts: [host(cpu: 95, disk: 95)]),
            Step(time: 660, hosts: [host(cpu: 95, disk: 95)], sends: ["cpu:studio"]),
        ]),
        Scenario(name: "muting a delivered metric clears once and unmuting stays quiet", steps: [
            Step(time: 0, hosts: [host(cpu: 95)]),
            Step(time: 300, hosts: [host(cpu: 95)], sends: ["cpu:studio"]),
            Step(time: 360, hosts: [host(cpu: 95)], muted: [key(.cpu)], clears: ["cpu:studio"]),
            Step(time: 420, hosts: [host(cpu: 95)], muted: [key(.cpu)]),
            Step(time: 480, hosts: [host(cpu: 95)]),
            Step(time: 900, hosts: [host(cpu: 95)]),
        ]),
        Scenario(name: "recovery while muted re-arms", steps: [
            Step(time: 0, hosts: [host(cpu: 95)]),
            Step(time: 300, hosts: [host(cpu: 95)], sends: ["cpu:studio"]),
            Step(time: 360, hosts: [host(cpu: 95)], muted: [key(.cpu)], clears: ["cpu:studio"]),
            Step(time: 420, hosts: [host(cpu: 10)], muted: [key(.cpu)]),
            Step(time: 480, hosts: [host(cpu: 95)]),
            Step(time: 780, hosts: [host(cpu: 95)], sends: ["cpu:studio"]),
        ]),
    ]

    private static let baselines = [
        Scenario(
            name: "cold enable baselines existing red but not hover",
            startsArmed: false,
            steps: [
                Step(time: 0, hosts: []),
                Step(time: 60, hosts: [host(cpu: 95, disk: 85)]),
                Step(time: 120, hosts: [host(cpu: 95, disk: 95)]),
                Step(time: 420, hosts: [host(cpu: 95, disk: 95)], sends: ["disk:studio"]),
                Step(time: 480, hosts: [host(cpu: 10, disk: 95)]),
                Step(time: 540, hosts: [host(cpu: 95, disk: 95)]),
                Step(time: 840, hosts: [host(cpu: 95, disk: 95)], sends: ["cpu:studio"]),
            ]
        ),
        Scenario(name: "relaunch keeps baseline and pending start", startsArmed: false, steps: [
            Step(time: 0, hosts: [host(cpu: 95)]),
            Step(time: 60, hosts: [host(cpu: 95, disk: 95)]),
            Step(time: 359, hosts: [host(cpu: 95, disk: 95)], relaunch: true),
            Step(time: 360, hosts: [host(cpu: 95, disk: 95)], sends: ["disk:studio"]),
            Step(time: 420, hosts: [host()], relaunch: true,
                 clears: ["cpu:studio", "disk:studio"]),
        ]),
        Scenario(name: "relaunch before a baseline still baselines", startsArmed: false, steps: [
            Step(time: 0, hosts: []),
            Step(time: 60, hosts: [host(cpu: 95)], relaunch: true),
            Step(time: 360, hosts: [host(cpu: 95)]),
        ]),
    ]

    @Test(arguments: thresholds + windows + failures + exclusions + baselines)
    func decisions(scenario: Scenario) throws {
        var tracker = RedStateTracker(persistedConditions: scenario.startsArmed ? [:] : nil)
        for step in scenario.steps {
            if step.relaunch {
                let saved = try JSONEncoder().encode(tracker.persistedConditions)
                tracker = try RedStateTracker(persistedConditions: JSONDecoder().decode(
                    [NotificationKey: RedConditionState]?.self, from: saved
                ))
            }
            if step.fetchFails {
                tracker.clearPending()
                continue
            }
            let prior = tracker.conditions
            let evaluation = tracker.evaluate(
                snapshot: FleetSnapshot(
                    hosts: step.hosts, collectedAt: Date(timeIntervalSince1970: step.time)
                ),
                hiddenHostIDs: step.hidden,
                mutedKeys: step.muted
            )
            let sent = evaluation.notificationsToSend.map(\.key.notificationIdentifier)
            #expect(sent == step.sends, "t=\(step.time)")
            #expect(evaluation.identifiersToClear == step.clears, "t=\(step.time)")
            if step.deliveryFails {
                for key in evaluation.notificationsToSend.map(\.key) {
                    tracker.revertFailedDelivery(key, to: prior[key])
                }
            }
        }
    }

    @Test(arguments: [
        (host(operatingSystem: .macOS, hardware: .init(productCode: "Mac15,6")), true),
        (host(operatingSystem: .macOS, hardware: .init(productCode: "Mac14,14")), false),
        (host(operatingSystem: .macOS, hardware: .init(productCode: "Mac16,10")), false),
        (host(operatingSystem: .macOS, hardware: .init(productName: "Mac15.6")), true),
        (host(operatingSystem: .macOS,
              hardware: .init(productName: "MacBook Pro (Mac18.1)")), true),
        (host(operatingSystem: .macOS,
              hardware: .init(productName: "MacBook Pro (Mac999.1)")), true),
        (host(operatingSystem: .linux, hardware: .init(productName: "MacBook Pro")), false),
        (host(formFactor: .macBookPro), true),
    ])
    func macBookDetection(host: HostTelemetry, expected: Bool) {
        #expect(host.isMacBook == expected)
    }
}

private extension RedStateMonitorTests {
    static let failures = [
        Scenario(name: "failed fetch restarts the window", steps: [
            Step(time: 0, hosts: [host(cpu: 95)]),
            Step(time: 60, hosts: [], fetchFails: true),
            Step(time: 360, hosts: [host(cpu: 95)]),
            Step(time: 659, hosts: [host(cpu: 95)]),
            Step(time: 660, hosts: [host(cpu: 95)], sends: ["cpu:studio"]),
        ]),
        Scenario(name: "failed fetch keeps suppression", steps: [
            Step(time: 0, hosts: [host(disk: 95)]),
            Step(time: 300, hosts: [host(disk: 95)], sends: ["disk:studio"]),
            Step(time: 360, hosts: [], fetchFails: true),
            Step(time: 720, hosts: [host(disk: 95)]),
            Step(time: 1020, hosts: [host(disk: 95)]),
        ]),
        Scenario(name: "failed delivery retries until delivered", steps: [
            Step(time: 0, hosts: [host(cpu: 95)]),
            Step(time: 300, hosts: [host(cpu: 95)], deliveryFails: true, sends: ["cpu:studio"]),
            Step(time: 360, hosts: [host(cpu: 95)], sends: ["cpu:studio"]),
            Step(time: 420, hosts: [host(cpu: 95)]),
        ]),
    ]
}
