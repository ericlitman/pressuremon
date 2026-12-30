import Foundation

public enum T3ServerKind: String, Codable, Sendable { case local, remote }

public struct T3SavedServer: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var label: String
    public var endpointURL: URL
    public var kind: T3ServerKind
    public var environmentID: String
    public init(label: String, endpointURL: URL, kind: T3ServerKind, environmentID: String) {
        id = kind == .local ? "local" : endpointURL.absoluteString
        self.label = label
        self.endpointURL = endpointURL
        self.kind = kind
        self.environmentID = environmentID
    }
}

public struct T3Grant: Codable, Sendable, Equatable {
    public var accessToken: String
    public var refreshToken: String?
    public var clientID: String
    public var issuer: String
    public var tokenEndpoint: URL
    public var revocationEndpoint: URL?
    public var scope: String
    public var expiresAt: Date?
}

public struct T3EnvironmentInfo: Codable, Sendable, Equatable {
    public var id: String
    public var label: String
    public var hostname: String?
    public init(id: String, label: String, hostname: String? = nil) {
        self.id = id
        self.label = label
        self.hostname = hostname
    }
}

public struct T3ThreadSummary: Codable, Sendable, Equatable {
    public var threadId: String
    public var status: String
    public init(threadId: String, status: String) {
        self.threadId = threadId
        self.status = status
    }
}

public struct T3WorkflowStepSummary: Codable, Sendable, Equatable {
    public var name: String
    public var kind: String
    public var status: String
    public var attempts: Int
    public var threadId: String?
    public var environmentId: String?
    public init(name: String, kind: String = "agent", status: String = "running",
                attempts: Int = 1, threadId: String? = nil, environmentId: String? = nil)
    {
        self.name = name
        self.kind = kind
        self.status = status
        self.attempts = attempts
        self.threadId = threadId
        self.environmentId = environmentId
    }
}

public struct T3WorkflowRunSummary: Codable, Sendable, Equatable {
    public var runId: String
    public var status: String
    public var steps: [T3WorkflowStepSummary]
    public init(runId: String, status: String, steps: [T3WorkflowStepSummary]) {
        self.runId = runId
        self.status = status
        self.steps = steps
    }
}

public enum T3HostSessionState: Sendable, Equatable {
    case count(Int)
    case unavailable
}

public enum T3ThreadReading: Sendable, Equatable {
    case threads([T3ThreadSummary])
    case unavailable
}

public enum T3WorkflowReading: Sendable, Equatable {
    case unsupported
    case runs([T3WorkflowRunSummary])
    case unavailable
}

public struct T3EnvironmentReading: Sendable, Equatable {
    public var info: T3EnvironmentInfo
    public var threads: T3ThreadReading
    public init(info: T3EnvironmentInfo, threads: T3ThreadReading) {
        self.info = info
        self.threads = threads
    }
}

public struct T3ServerReading: Sendable, Equatable {
    public var serverID: String
    public var origin: String
    public var environmentID: String
    public var environments: [T3EnvironmentReading]
    public var workflows: T3WorkflowReading
    public var failure: T3Error?
    public init(serverID: String, origin: String, environmentID: String,
                environments: [T3EnvironmentReading], workflows: T3WorkflowReading = .unsupported,
                failure: T3Error? = nil)
    {
        self.serverID = serverID
        self.origin = origin
        self.environmentID = environmentID
        self.environments = environments
        self.workflows = workflows
        self.failure = failure
    }
}

public struct T3FleetSnapshot: Sendable, Equatable {
    public var servers: [T3ServerReading]
    public init(servers: [T3ServerReading] = []) {
        self.servers = servers
    }
}

public enum T3Error: LocalizedError, Sendable, Equatable {
    case notFound, stopped, mismatch, unreachable, invalidResponse
    case expired, denied, notReadOnly, sessionExpired, repeatedCursor
    case keychain(Int32)

    public var errorDescription: String? {
        switch self {
        case .notFound: "T3 not found."
        case .stopped: "T3 isn’t running."
        case .mismatch: "This T3 server’s identity doesn’t match."
        case .unreachable: "Can’t reach T3."
        case .invalidResponse, .repeatedCursor: "T3 returned an unexpected response."
        case .expired: "T3 access expired."
        case .denied: "T3 denied access."
        case .notReadOnly: "Choose read-only access when you approve Pressuremon in T3."
        case .sessionExpired: "The T3 session expired."
        case let .keychain(status): "Keychain error \(status)."
        }
    }
}

public enum T3EndpointError: LocalizedError, Sendable, Equatable {
    case empty, notHTTPS, invalidAddress, credentials, queryOrFragment, unsupportedPath

    public var errorDescription: String? {
        switch self {
        case .empty: "Enter a T3 address."
        case .notHTTPS: "Use an https:// address."
        case .invalidAddress: "Not a valid address."
        case .credentials: "Remove the user name and password from the address."
        case .queryOrFragment: "Remove everything after “?” or “#” from the address."
        case .unsupportedPath: "Use an address that ends in /mcp."
        }
    }
}

public enum T3Endpoint {
    public static func parseRemoteEndpoint(_ rawInput: String) -> Result<URL, T3EndpointError> {
        let input = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return .failure(.empty) }
        guard var components = URLComponents(string: input) else {
            return .failure(.invalidAddress)
        }
        guard components.scheme?.lowercased() == "https" else { return .failure(.notHTTPS) }
        guard components.user == nil, components.password == nil else {
            return .failure(.credentials)
        }
        guard components.query == nil, components.fragment == nil else {
            return .failure(.queryOrFragment)
        }
        guard let host = components.host, !host.isEmpty else { return .failure(.invalidAddress) }
        guard ["", "/", "/mcp"].contains(components.path) else {
            return .failure(.unsupportedPath)
        }
        components.scheme = "https"
        components.host = host.lowercased()
        components.path = "/mcp"
        if components.port == 443 {
            components.port = nil
        }
        return components.url.map(Result.success) ?? .failure(.invalidAddress)
    }
}

public enum T3CallbackError: LocalizedError, Sendable, Equatable {
    case wrongRedirect, duplicateParameter, stateMismatch, issuerMismatch, denied, missingCode

    public var errorDescription: String? {
        self == .denied ? "T3 denied access." : "T3 returned an invalid sign-in response."
    }
}

public enum T3Callback {
    public static func validateCallback(
        _ url: URL, redirect: URL, state: String, issuer: String
    ) -> Result<String, T3CallbackError> {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return .failure(.wrongRedirect)
        }
        let items = components.queryItems ?? []
        components.query = nil
        guard components.url == redirect else { return .failure(.wrongRedirect) }
        guard Set(items.map(\.name)).count == items.count else {
            return .failure(.duplicateParameter)
        }
        func value(_ name: String) -> String? {
            items.first { $0.name == name }?.value
        }
        guard value("state") == state else { return .failure(.stateMismatch) }
        guard value("iss") == issuer else { return .failure(.issuerMismatch) }
        guard value("error") == nil else { return .failure(.denied) }
        guard let code = value("code"), !code.isEmpty else { return .failure(.missingCode) }
        return .success(code)
    }
}
