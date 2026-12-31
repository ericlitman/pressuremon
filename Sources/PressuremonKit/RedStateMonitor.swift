import Foundation
import UniformTypeIdentifiers

public extension HardwareInfo {
    var appleDeviceType: UTType? {
        let listedCode = productCode.flatMap { $0.isEmpty ? nil : $0 }
        guard let code = listedCode ?? productName.map(HardwareInfo.appleProductCode),
              !code.isEmpty,
              let type = UTType(
                  tag: code,
                  tagClass: UTTagClass(rawValue: "com.apple.device-model-code"),
                  conformingTo: nil
              ),
              !type.isDynamic
        else { return nil }
        return type
    }
}

public extension HostTelemetry {
    var isMacBook: Bool {
        if formFactor == .macBookPro {
            return true
        }
        guard operatingSystem == .macOS else { return false }
        if let type = hardware.appleDeviceType, let laptop = UTType("com.apple.mac.laptop"),
           type.conforms(to: laptop)
        {
            return true
        }
        return [hardware.productCode, hardware.productName, hardware.model]
            .compactMap(\.self)
            .contains { $0.localizedCaseInsensitiveContains("macbook") }
    }
}

public enum NotificationMetric: String, Codable, Sendable, Hashable, CaseIterable {
    case cpu, memory, disk, alerts, status

    public var displayName: String {
        switch self {
        case .cpu: "CPU"
        case .memory: "Memory"
        case .disk: "Disk"
        case .alerts: "Alerts"
        case .status: "Status"
        }
    }

    public var sortOrder: Int {
        switch self {
        case .cpu: 0
        case .memory: 1
        case .disk: 2
        case .alerts: 3
        case .status: 4
        }
    }

    public func isRed(for host: HostTelemetry) -> Bool {
        switch self {
        case .cpu, .memory, .disk:
            guard host.status == .reachable, let percent = percent(for: host) else { return false }
            return percent >= RedStateTracker.redThresholdPercent
        case .alerts:
            return host.status == .reachable && !host.criticalAlerts.isEmpty
        case .status:
            return !host.isMacBook && (host.status == .stale || host.status == .offline)
        }
    }

    func percent(for host: HostTelemetry) -> Double? {
        switch self {
        case .cpu: host.cpu.percent
        case .memory: host.memory.percent
        case .disk: host.disk.percentUsed
        case .alerts, .status: nil
        }
    }
}

public struct NotificationKey: Codable, Sendable, Hashable {
    public var hostID: String
    public var metric: NotificationMetric
    public var notificationIdentifier: String {
        "\(metric.rawValue):\(hostID)"
    }

    public init(hostID: String, metric: NotificationMetric) {
        self.hostID = hostID
        self.metric = metric
    }
}

public struct MutedNotification: Codable, Sendable, Equatable, Identifiable {
    public var serverURL: String
    public var key: NotificationKey
    public var hostName: String
    public var id: String {
        "\(serverURL)|\(key.notificationIdentifier)"
    }

    public init(serverURL: String, key: NotificationKey, hostName: String) {
        self.serverURL = serverURL
        self.key = key
        self.hostName = hostName
    }
}

public enum RedConditionState: Codable, Sendable, Equatable {
    case pending(since: Date)
    case suppressed(delivered: Bool)
}

public struct NotificationEvent: Sendable, Equatable {
    public var key: NotificationKey
    public var hostName: String
    public var title: String
    public var body: String
    public var muteActionTitle: String

    init(host: HostTelemetry, metric: NotificationMetric) {
        let name = host.displayName
        let percent = String(format: "%.0f", metric.percent(for: host) ?? 0)
        key = NotificationKey(hostID: host.id, metric: metric)
        hostName = name
        muteActionTitle = "Mute \(name) \(metric.displayName)"
        switch metric {
        case .cpu:
            title = "\(name) CPU is \(percent)%"
            body = host.cpu.value.map { String(format: "load %.1f", $0) } ?? ""
        case .memory:
            title = "\(name) memory is \(percent)% full"
            body = if let used = host.memory.usedGB, let total = host.memory.totalGB {
                String(format: "%.1f / %.0f GB", used, total)
            } else {
                ""
            }
        case .disk:
            title = "\(name) disk is \(percent)% full"
            body = host.disk.freeGB.map { String(format: "%.0f GB free", $0) } ?? ""
        case .alerts:
            let alerts = host.criticalAlerts
            title = alerts.count == 1
                ? "\(name) critical alert" : "\(name) has \(alerts.count) critical alerts"
            body = alerts.first.map { $0.summary.isEmpty ? $0.name : $0.summary } ?? ""
        case .status:
            let isStale = host.status == .stale
            title = isStale ? "\(name) is stale" : "\(name) is offline"
            body = isStale ? "Not reporting to Netdata" : "Disconnected from Netdata"
        }
    }
}

public struct RedStateEvaluation: Sendable, Equatable {
    public var notificationsToSend: [NotificationEvent] = []
    public var identifiersToClear: [String] = []
}

public struct RedStateTracker: Sendable, Equatable {
    public static let redThresholdPercent = 90.0
    public static let recoveryThresholdPercent = 80.0
    public static let sustainedDuration: TimeInterval = 300

    public var baselineEstablished: Bool
    public var conditions: [NotificationKey: RedConditionState]

    public init(persistedConditions: [NotificationKey: RedConditionState]?) {
        baselineEstablished = persistedConditions != nil
        conditions = (persistedConditions ?? [:]).mapValues { state in
            switch state {
            case .pending: state
            case .suppressed: .suppressed(delivered: true)
            }
        }
    }

    public var persistedConditions: [NotificationKey: RedConditionState]? {
        baselineEstablished ? conditions : nil
    }

    public mutating func evaluate(
        snapshot: FleetSnapshot,
        hiddenHostIDs: Set<String>,
        mutedKeys: Set<NotificationKey>,
        now: Date? = nil
    ) -> RedStateEvaluation {
        let hiddenByName = snapshot.hosts.filter { hiddenHostIDs.contains($0.nodeName) }
        let hiddenIDs = hiddenHostIDs.union(hiddenByName.map(\.id))
        let includedHosts = snapshot.hosts.filter { !hiddenIDs.contains($0.id) }
        guard baselineEstablished else {
            if !snapshot.hosts.isEmpty {
                establishBaseline(hosts: includedHosts, mutedKeys: mutedKeys)
            }
            return RedStateEvaluation()
        }

        var evaluation = RedStateEvaluation()
        for hostID in hiddenIDs {
            evaluation.identifiersToClear += clearHost(hostID)
        }
        dropPending(absentFrom: Set(snapshot.hosts.map(\.id)))
        for host in includedHosts {
            for metric in NotificationMetric.allCases {
                let key = NotificationKey(hostID: host.id, metric: metric)
                let observation = Observation(host: host, metric: metric)
                let transition = mutedKeys.contains(key)
                    ? advanceMuted(key, observation: observation)
                    : advance(key, observation: observation, at: now ?? snapshot.collectedAt)
                switch transition {
                case .notify:
                    evaluation.notificationsToSend.append(
                        NotificationEvent(host: host, metric: metric)
                    )
                case .clear:
                    evaluation.identifiersToClear.append(key.notificationIdentifier)
                case nil:
                    break
                }
            }
        }
        return evaluation
    }

    public mutating func markMuted(_ key: NotificationKey) -> String? {
        switch conditions[key] {
        case .pending:
            conditions[key] = nil
            return nil
        case .suppressed(delivered: true):
            conditions[key] = .suppressed(delivered: false)
            return key.notificationIdentifier
        case .suppressed(delivered: false), nil:
            return nil
        }
    }

    public mutating func clearHost(_ hostID: String) -> [String] {
        NotificationMetric.allCases.compactMap { metric in
            let key = NotificationKey(hostID: hostID, metric: metric)
            let removed = conditions.removeValue(forKey: key)
            return removed == .suppressed(delivered: true) ? key.notificationIdentifier : nil
        }
    }

    public mutating func clearPending() {
        dropPending(absentFrom: [])
    }

    public mutating func revertFailedDelivery(
        _ key: NotificationKey, to prior: RedConditionState?
    ) {
        if conditions[key] == .suppressed(delivered: true) {
            conditions[key] = prior
        }
    }

    private mutating func establishBaseline(
        hosts: [HostTelemetry], mutedKeys: Set<NotificationKey>
    ) {
        baselineEstablished = true
        for host in hosts {
            for metric in NotificationMetric.allCases where metric.isRed(for: host) {
                let key = NotificationKey(hostID: host.id, metric: metric)
                if !mutedKeys.contains(key) {
                    conditions[key] = .suppressed(delivered: false)
                }
            }
        }
    }

    private mutating func dropPending(absentFrom hostIDs: Set<String>) {
        conditions = conditions.filter { key, state in
            if case .pending = state {
                return hostIDs.contains(key.hostID)
            }
            return true
        }
    }

    private mutating func advanceMuted(
        _ key: NotificationKey, observation: Observation
    ) -> Transition? {
        let deliveredIdentifier = markMuted(key)
        if observation == .recovered {
            conditions[key] = nil
        }
        return deliveredIdentifier == nil ? nil : .clear
    }

    private mutating func advance(
        _ key: NotificationKey, observation: Observation, at timestamp: Date
    ) -> Transition? {
        switch (conditions[key], observation) {
        case (nil, .red):
            conditions[key] = .pending(since: timestamp)
        case let (.pending(since)?, .red):
            if timestamp.timeIntervalSince(since) >= Self.sustainedDuration {
                conditions[key] = .suppressed(delivered: true)
                return .notify
            }
        case (.pending?, _):
            conditions[key] = nil
        case let (.suppressed(delivered)?, .recovered):
            conditions[key] = nil
            return delivered ? .clear : nil
        case (.suppressed?, _), (nil, _):
            break
        }
        return nil
    }
}

private enum Transition { case notify, clear }

private enum Observation {
    case red, hover, recovered, unobserved

    init(host: HostTelemetry, metric: NotificationMetric) {
        if metric.isRed(for: host) {
            self = .red
            return
        }
        switch metric {
        case .cpu, .memory, .disk:
            if host.status == .reachable, let percent = metric.percent(for: host) {
                self = percent < RedStateTracker.recoveryThresholdPercent ? .recovered : .hover
            } else {
                self = .unobserved
            }
        case .alerts:
            self = host.status == .reachable ? .recovered : .unobserved
        case .status:
            self = host.isMacBook || host.status == .reachable ? .recovered : .unobserved
        }
    }
}

private extension HostTelemetry {
    var criticalAlerts: [HostAlert] {
        alerts.filter { $0.status == "CRITICAL" }
    }
}
