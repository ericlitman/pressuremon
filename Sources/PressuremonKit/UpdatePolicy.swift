import Foundation

public enum UpdatePolicy {
    public static func isConfigured(bundle: Bundle) -> Bool {
        bundle.bundleURL.pathExtension == "app" && isConfigured(
            feedURL: bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String,
            publicEDKey: bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String
        )
    }

    static func isConfigured(feedURL: String?, publicEDKey: String?) -> Bool {
        guard let feedURL, isAllowedFeed(feedURL),
              let publicEDKey, let key = Data(base64Encoded: publicEDKey)
        else { return false }
        return key.count == 32
    }

    private static func isAllowedFeed(_ feedURL: String) -> Bool {
        guard let url = URL(string: feedURL, encodingInvalidCharacters: false),
              let host = url.host(percentEncoded: false)?.lowercased(), !host.isEmpty
        else { return false }
        switch url.scheme?.lowercased() {
        case "https": return true
        case "http": return ["localhost", "127.0.0.1", "::1"].contains(host)
        default: return false
        }
    }
}
