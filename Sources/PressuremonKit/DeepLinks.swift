import Foundation

public enum DeepLinks {
    public static func netdata(base: URL, node: String) -> URL? {
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        components?.path = "/"
        components?.fragment = "host=\(node)"
        return components?.url
    }

    public static func ssh(host: String, user: String? = nil) -> URL? {
        build(scheme: "ssh", host: host, user: user)
    }

    public static func vnc(host: String) -> URL? {
        build(scheme: "vnc", host: host, user: nil)
    }

    private static func build(scheme: String, host: String, user: String?) -> URL? {
        var components = URLComponents(); components.scheme = scheme
        components.host = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        components.user = user
        return components.url
    }
}
