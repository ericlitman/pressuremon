import Foundation
import Network

public extension T3FleetSnapshot {
    func aggregateSessions(hosts: [HostTelemetry]) -> [HostTelemetry.ID: T3HostSessionState] {
        let sessions = sessionsByEnvironment()
        let infos = Dictionary(
            grouping: servers.flatMap(\.environments).map(\.info), by: \.id
        )
        var states: [HostTelemetry.ID: T3HostSessionState] = [:]
        for (environmentID, infos) in infos {
            guard let host = Self.host(for: infos, in: hosts) else { continue }
            switch (states[host], sessions[environmentID]) {
            case (nil, nil): states[host] = .unavailable
            case (_, nil): break
            case let (.count(count), keys?): states[host] = .count(count + keys.count)
            case let (_, keys?): states[host] = .count(keys.count)
            }
        }
        return states
    }

    private func sessionsByEnvironment() -> [String: Set<SessionKey>] {
        var sessions: [String: Set<SessionKey>] = [:]
        for environment in servers.flatMap(\.environments) {
            guard case let .threads(threads) = environment.threads else { continue }
            let active = threads.filter { T3ActiveStatus.threads.contains($0.status) }
            sessions[environment.info.id, default: []]
                .formUnion(active.map { .thread($0.threadId) })
        }
        for server in servers {
            for run in server.workflows ?? []
                where T3ActiveStatus.workflowRuns.contains(run.status)
            {
                for step in run.steps where step.kind == "agent" && step.status == "running" {
                    let key = step.threadId.map(SessionKey.thread) ?? .step(
                        environmentID: server.environmentID, runID: run.runId,
                        name: step.name, attempts: step.attempts
                    )
                    sessions[step.environmentId ?? server.environmentID]?.insert(key)
                }
            }
        }
        for server in servers {
            let own = server.environments.first { $0.info.id == server.environmentID }
            if own?.threads == .unavailable {
                sessions[server.environmentID] = nil
            }
        }
        return sessions
    }

    private static func host(
        for infos: [T3EnvironmentInfo], in hosts: [HostTelemetry]
    ) -> HostTelemetry.ID? {
        let hostnames = Set(infos.compactMap(\.hostname).map(normalized))
        let labels = Set(infos.map(\.label).map(normalized))
        let tiers: [(Set<String>) -> Bool] = [
            { !$0.filter { $0.contains(".") }.isDisjoint(with: hostnames) },
            { !Set($0.compactMap(shortName)).isDisjoint(with: hostnames.compactMap(shortName)) },
            { !$0.union($0.compactMap(shortName)).isDisjoint(with: labels) },
        ]
        for matches in tiers {
            let matched = hosts.filter { host in
                matches(Set([host.nodeName, host.tailscaleDNS].compactMap(\.self).map(normalized)))
            }
            if !matched.isEmpty {
                return matched.count == 1 ? matched[0].id : nil
            }
        }
        return nil
    }

    private static func normalized(_ name: String) -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return name.hasSuffix(".") ? String(name.dropLast()) : name
    }

    private static func shortName(_ name: String) -> String? {
        guard IPv4Address(name) == nil else { return nil }
        return name.split(separator: ".").first.map(String.init)
    }
}

enum T3ActiveStatus {
    static let threads = ["preparing", "starting", "running"]
    static let workflowRuns = ["running", "waiting", "paused"]
}

private enum SessionKey: Hashable {
    case thread(String)
    case step(environmentID: String, runID: String, name: String, attempts: Int)
}
