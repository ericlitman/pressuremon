import Foundation
import PressuremonKit

@MainActor
final class T3ServerPoll {
    private let server: T3SavedServer
    private let changed: () -> Void
    private var clients: [T3Source: T3MCPClient] = [:]
    private var tasks: [T3Source: Task<Void, Never>] = [:]
    private var threads: [String: T3EnvironmentReading] = [:]
    private var links: [T3Link]?
    private var workflows: [T3WorkflowRunSummary]?
    private var pendingOwn: T3EnvironmentReading?
    private var pendingRuns: [T3WorkflowRunSummary]?
    private var failures: [T3Source: T3Error] = [:]

    init(server: T3SavedServer, changed: @escaping () -> Void) {
        self.server = server
        self.changed = changed
    }

    var linkedCount: Int? {
        links?.count
    }

    var failure: T3Error? {
        failures[.threads(server.environmentID)] ?? failures[.workflows]
            ?? failures[.links] ?? failures.values.first
    }

    var reading: T3ServerReading {
        let id = server.environmentID
        let own = threads[id]
        let info = own?.info ?? T3EnvironmentInfo(
            id: id, label: server.label, hostname: server.hostname
        )
        let linked = (links ?? []).map { link in
            T3EnvironmentReading(
                info: T3EnvironmentInfo(id: link.environmentId, label: link.label),
                threads: threads[link.environmentId]?.threads ?? .unavailable
            )
        }
        let ownThreads = workflows == nil ? .unavailable : own?.threads ?? .unavailable
        return T3ServerReading(
            serverID: server.id, environmentID: id,
            environments: [T3EnvironmentReading(info: info, threads: ownThreads)] + linked,
            workflows: workflows
        )
    }

    func tick() {
        start(.threads(server.environmentID))
        start(.links)
        start(.workflows)
        for link in links ?? [] where link.status == "reachable" {
            start(.threads(link.environmentId))
        }
    }

    func forgetWorkflows() {
        tasks.removeValue(forKey: .workflows)?.cancel()
        clients[.workflows] = nil
        pendingRuns = nil
    }

    func stop() {
        for task in tasks.values {
            task.cancel()
        }
        tasks.removeAll()
        pendingOwn = nil
        pendingRuns = nil
    }

    private func start(_ source: T3Source) {
        guard tasks[source] == nil else { return }
        let client = clients[source] ?? T3MCPClient(server: server, source: source)
        clients[source] = client
        tasks[source] = Task {
            do {
                let result = try await client.collect()
                guard !Task.isCancelled else { return }
                failures[source] = nil
                apply(result)
            } catch {
                guard !Task.isCancelled else { return }
                failures[source] = error is DecodingError ? .invalidResponse
                    : error as? T3Error ?? .unreachable
                switch source {
                case let .threads(id):
                    threads[id] = nil
                    if id == server.environmentID {
                        pendingOwn = nil
                        workflows = pendingRuns ?? workflows
                    }
                case .workflows:
                    workflows = nil
                    pendingRuns = nil
                case .links: break
                }
            }
            tasks[source] = nil
            changed()
        }
    }

    private func apply(_ result: T3SourceReading) {
        switch result {
        case let .threads(environment) where environment.info.id == server.environmentID:
            pendingOwn = environment
        case let .threads(environment):
            threads[environment.info.id] = environment
        case let .links(updated):
            updateLinks(updated)
        case let .workflows(runs):
            pendingRuns = runs
            if threads[server.environmentID] == nil {
                workflows = runs
            }
        }
        if let pendingOwn, let pendingRuns {
            threads[server.environmentID] = pendingOwn
            workflows = pendingRuns
            self.pendingOwn = nil
            self.pendingRuns = nil
        }
    }

    private func updateLinks(_ updated: [T3Link]) {
        let reachable = Set(updated.filter { $0.status == "reachable" }.map(\.environmentId))
        for link in links ?? [] where !reachable.contains(link.environmentId) {
            let source = T3Source.threads(link.environmentId)
            tasks.removeValue(forKey: source)?.cancel()
            clients[source] = nil
            failures[source] = nil
            threads[link.environmentId] = nil
        }
        links = updated
        for id in reachable where clients[.threads(id)] == nil {
            start(.threads(id))
        }
    }
}
