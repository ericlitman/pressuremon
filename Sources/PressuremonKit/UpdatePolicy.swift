import Foundation

public enum UpdatePolicy {
    public static func isConfigured(
        isBundledApp: Bool, feedURL: String?, publicEDKey: String?, requireHTTPS: Bool = true
    ) -> Bool {
        guard isBundledApp,
              let feedURL, isAllowedFeed(feedURL, requireHTTPS: requireHTTPS),
              let publicEDKey, let key = Data(base64Encoded: publicEDKey)
        else { return false }
        return key.count == 32
    }

    public static func formattedVersion(shortVersion: String?, buildVersion: String?) -> String {
        let short = shortVersion?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let build = buildVersion?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !short.isEmpty else { return build }
        return build.isEmpty || build == short ? short : "\(short) (\(build))"
    }

    private static func isAllowedFeed(_ feedURL: String, requireHTTPS: Bool) -> Bool {
        guard let url = URL(string: feedURL),
              let host = url.host(percentEncoded: false)?.lowercased(), !host.isEmpty
        else { return false }
        switch url.scheme?.lowercased() {
        case "https": return true
        case "http": return !requireHTTPS && ["localhost", "127.0.0.1", "::1"].contains(host)
        default: return false
        }
    }
}
