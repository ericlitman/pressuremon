import Darwin
import Foundation

public struct T3LocalServer: Sendable, Equatable {
    public var endpointURL: URL
    public var environment: T3EnvironmentInfo
}

public enum T3Discovery {
    @concurrent public static func discover() async throws -> T3LocalServer {
        let endpoint = try runningEndpoint()
        let environment = try await environment(at: endpoint)
        guard environment.id == savedEnvironmentID else { throw T3Error.mismatch }
        return T3LocalServer(endpointURL: endpoint, environment: environment)
    }

    @concurrent public static func environment(at endpoint: URL) async throws
        -> T3EnvironmentInfo
    {
        struct Descriptor: Decodable {
            var environmentId: String
            var label: String
        }
        let descriptor: Descriptor = try await T3HTTP.json(
            URLRequest(url: T3HTTP.sibling(of: endpoint, "/.well-known/t3/environment"))
        )
        return T3EnvironmentInfo(id: descriptor.environmentId, label: descriptor.label)
    }

    static func verifyLocal(_ server: T3SavedServer) throws {
        guard server.kind == .local else { return }
        guard try runningEndpoint() == server.endpointURL,
              server.environmentID == savedEnvironmentID else { throw T3Error.mismatch }
    }

    @concurrent public static func createPairingCode(
        ttl: String, label: String, scope: String
    ) async throws -> String {
        struct Issued: Decodable { var credential: String }
        return try await JSONDecoder().decode(Issued.self, from: run([
            "auth", "pairing", "create", "--ttl", ttl, "--json",
            "--label", label, "--scope", scope,
        ])).credential
    }

    private static var home: URL {
        if let path = ProcessInfo.processInfo.environment["T3CODE_HOME"], !path.isEmpty {
            return URL(filePath: path)
        }
        return URL.homeDirectory.appending(path: ".t3")
    }

    private static var savedEnvironmentID: String? {
        try? String(
            contentsOf: home.appending(path: "userdata/environment-id"), encoding: .utf8
        ).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func runningEndpoint() throws -> URL {
        struct Runtime: Decodable {
            var pid: Int32
            var origin: URL
            var startedAt: String
        }
        guard let data = try? Data(
            contentsOf: home.appending(path: "userdata/server-runtime.json")
        ) else { throw T3Error.notFound }
        let runtime = try JSONDecoder().decode(Runtime.self, from: data)
        let recordedStart = try Date.ISO8601FormatStyle(includingFractionalSeconds: true)
            .parse(runtime.startedAt)
        guard let processStart = startDate(of: runtime.pid), processStart <= recordedStart else {
            throw T3Error.stopped
        }
        guard runtime.origin.isLoopback else { throw T3Error.mismatch }
        return runtime.origin.appending(path: "mcp")
    }

    private static func startDate(of pid: Int32) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec)
            + TimeInterval(info.pbi_start_tvusec) / 1_000_000)
    }

    private static func run(_ arguments: [String]) async throws -> Data {
        let command = T3Command(arguments: arguments, home: home, searchPath: searchPath)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result { try command.output() })
                }
            }
        } onCancel: {
            command.cancel()
        }
    }

    private static var searchPath: String {
        struct State: Decodable { var activeVersion: String }
        var directories = [home.appending(path: "bin").path]
        if let data = try? Data(
            contentsOf: home.appending(path: "runtime/service-state.json")
        ), let version = try? JSONDecoder().decode(State.self, from: data).activeVersion {
            directories.append(
                home.appending(path: "runtime/versions").appending(component: version).path
            )
        }
        directories += [
            URL.homeDirectory.appending(path: ".local/bin").path,
            "/opt/homebrew/bin",
            "/usr/local/bin",
            ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin",
        ]
        return directories.joined(separator: ":")
    }
}

private final class T3Command: @unchecked Sendable {
    private let lock = NSLock()
    private let process = Process()
    private var isCancelled = false

    init(arguments: [String], home: URL, searchPath: String) {
        process.executableURL = URL(filePath: "/usr/bin/env")
        process.arguments = ["t3"] + arguments
        process.environment = ProcessInfo.processInfo.environment
            .merging(["T3CODE_HOME": home.path, "PATH": searchPath]) { $1 }
        process.standardError = FileHandle.nullDevice
    }

    func output() throws -> Data {
        let pipe = Pipe()
        try lock.withLock {
            guard !isCancelled else { throw CancellationError() }
            process.standardOutput = pipe
            try process.run()
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try lock.withLock {
            guard !isCancelled else { throw CancellationError() }
        }
        let commandNotFound: Int32 = 127
        guard process.terminationStatus != commandNotFound else { throw T3Error.notFound }
        guard process.terminationStatus == 0 else { throw T3Error.unreachable }
        return data
    }

    func cancel() {
        lock.withLock {
            isCancelled = true
            if process.isRunning {
                process.terminate()
            }
        }
    }
}
