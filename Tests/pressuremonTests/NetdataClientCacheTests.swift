import Foundation
@testable import PressuremonKit
import Testing

@Suite(.serialized)
struct NetdataClientCacheTests {
    @Test func defaultSessionDisablesCache() {
        let client = NetdataClient()
        #expect(client.session.configuration.urlCache == nil)
        #expect(
            client.session.configuration.requestCachePolicy
                == .reloadIgnoringLocalAndRemoteCacheData
        )
    }

    @Test func fetchFleetBypassesHTTPCacheAndRequestsUnalignedData() async throws {
        let session = cachedSession()
        defer { session.invalidateAndCancel() }

        let state = LockedCacheProbeState()
        CachingMockURLProtocol.handler = { makeCachingResponse(request: $0, state: state) }
        defer { CachingMockURLProtocol.handler = nil }

        let parent = try #require(URL(string: "http://parent.invalid:19999"))
        let client = NetdataClient(session: session)
        let first = try await client.fetchFleet(parent: parent)
        let second = try await client.fetchFleet(parent: parent)

        let firstRAM = try #require(first.hosts.first?.memory.percent)
        let secondRAM = try #require(second.hosts.first?.memory.percent)
        #expect(firstRAM > 85)
        #expect(secondRAM < 25)
        #expect(state.ramCalls == 2)
        #expect(state.allDataRequestsUnaligned)
        #expect(state.allPoliciesIgnoredCache)
    }

    private func cachedSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = URLCache(memoryCapacity: 4 * 1024 * 1024, diskCapacity: 0)
        configuration.requestCachePolicy = .useProtocolCachePolicy
        configuration.protocolClasses = [CachingMockURLProtocol.self]
        return URLSession(configuration: configuration)
    }
}

private func makeCachingResponse(
    request: URLRequest,
    state: LockedCacheProbeState
) -> (Int, Data) {
    let url = request.url!
    let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
    let context = queryItems?.first { $0.name == "scope_contexts" }?.value
    let options = queryItems?.first { $0.name == "options" }?.value
    let call = state.record(
        path: url.path,
        context: context,
        options: options,
        cachePolicy: request.cachePolicy
    )
    if url.path.hasSuffix("/nodes") {
        let nodes = #"{"nodes":[{"mg":"x11","nm":"x11","state":"reachable","labels":{}}]}"#
        return (200, Data(nodes.utf8))
    }
    if url.path.hasSuffix("/alerts") {
        return (200, Data(#"{}"#.utf8))
    }
    if context == "system.ram" {
        let used = call == 1 ? 27000.0 : 6000.0
        let free = 30000.0 - used
        let payload = #"{"labels":["time","used,x11","free,x11"],"#
            + #""data":[[1700000000,[\#(used),0,0],[\#(free),0,0]]]}"#
        return (200, Data(payload.utf8))
    }
    return (200, Data(#"{}"#.utf8))
}

private final class CachingMockURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, Data))?

    override static func canInit(with _: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url, let result = Self.handler?(request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        let expires = formatter.string(from: Date().addingTimeInterval(86400))
        let response = HTTPURLResponse(
            url: url,
            statusCode: result.0,
            httpVersion: "HTTP/1.1",
            headerFields: [
                "Content-Type": "application/json",
                "Cache-Control": "public, max-age=86400",
                "Expires": expires,
            ]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .allowed)
        client?.urlProtocol(self, didLoad: result.1)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class LockedCacheProbeState: @unchecked Sendable {
    private let lock = NSLock()
    private var _ramCalls = 0
    private var _allDataRequestsUnaligned = true
    private var _allPoliciesIgnoredCache = true

    func record(
        path: String,
        context: String?,
        options: String?,
        cachePolicy: URLRequest.CachePolicy
    ) -> Int {
        lock.lock()
        defer { lock.unlock() }
        if cachePolicy != .reloadIgnoringLocalAndRemoteCacheData {
            _allPoliciesIgnoredCache = false
        }
        if path.hasSuffix("/data"), options != "unaligned" {
            _allDataRequestsUnaligned = false
        }
        if context == "system.ram" {
            _ramCalls += 1
            return _ramCalls
        }
        return 0
    }

    var ramCalls: Int {
        lock.lock()
        defer { lock.unlock() }
        return _ramCalls
    }

    var allDataRequestsUnaligned: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _allDataRequestsUnaligned
    }

    var allPoliciesIgnoredCache: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _allPoliciesIgnoredCache
    }
}
