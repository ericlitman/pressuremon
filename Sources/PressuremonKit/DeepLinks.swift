import Foundation

public enum DeepLinks {
    public static func netdata(base: URL, node: String) -> URL? {
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        if components?.path.isEmpty == true {
            components?.path = "/"
        }
        components?.user = nil
        components?.password = nil
        components?.query = nil
        components?.fragment = "host=\(node)"
        return components?.url
    }

    public static func ssh(host: String) -> URL? {
        build(scheme: "ssh", host: host)
    }

    public static func vnc(host: String) -> URL? {
        build(scheme: "vnc", host: host)
    }

    private static func build(scheme: String, host: String) -> URL? {
        var components = URLComponents(); components.scheme = scheme
        components.host = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        return components.url
    }
}
