import Foundation

public enum ManualURLError: LocalizedError, Sendable, Equatable {
    case empty
    case unsupportedScheme
    case invalidAddress
    case credentials
    case queryOrFragment

    public var errorDescription: String? {
        switch self {
        case .empty: "Enter a hostname or address."
        case .unsupportedScheme: "Use an http:// or https:// address."
        case .invalidAddress: "Not a valid address."
        case .credentials: "Remove the user name and password from the address."
        case .queryOrFragment: "Remove everything after “?” or “#” from the address."
        }
    }
}

public enum NetdataURLParser {
    public static func parse(_ rawInput: String) -> Result<URL, ManualURLError> {
        let input = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return .failure(.empty) }
        let hasScheme = input.contains("://")
        guard var components = URLComponents(string: hasScheme ? input : "http://\(input)") else {
            return .failure(.invalidAddress)
        }
        guard ["http", "https"].contains(components.scheme?.lowercased()) else {
            return .failure(.unsupportedScheme)
        }
        guard components.user == nil, components.password == nil else {
            return .failure(.credentials)
        }
        guard components.query == nil, components.fragment == nil else {
            return .failure(.queryOrFragment)
        }
        guard let host = components.host, !host.isEmpty,
              !host.contains(where: \.isWhitespace)
        else { return .failure(.invalidAddress) }
        if !hasScheme {
            if components.port == nil {
                components.port = 19999
            } else if components.port != 19999, components.url?.isLoopback == false {
                components.scheme = "https"
            }
        }
        return components.url.map(Result.success) ?? .failure(.invalidAddress)
    }
}
