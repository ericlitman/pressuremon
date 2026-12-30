import Foundation
@testable import PressuremonKit
import Testing

@Suite(.serialized)
struct DiscoveryServiceTests {
    @Test func defaultDiscoverySessionUsesFiveSecondEphemeralTimeout() {
        let configuration = DiscoveryService().probeSession.configuration
        #expect(configuration.timeoutIntervalForRequest == 5)
        #expect(configuration.timeoutIntervalForResource == 5)
        #expect(!configuration.waitsForConnectivity)
    }

    @Test func streamingProbeYieldsFastCandidateAndPropagatesCancellation() async throws {
        let fastURL = try #require(URL(string: "http://fast:19999"))
        let slowURL = try #require(URL(string: "http://slow:19999"))
        let (fastYieldedStream, fastYielded) = AsyncStream.makeStream(of: DiscoveryCandidate.self)
        let (slowStartedStream, slowStarted) = AsyncStream.makeStream(of: Void.self)
        let (slowStoppedStream, slowStopped) = AsyncStream.makeStream(of: Void.self)
        StreamingMockURLProtocol.onSlowStart = { slowStarted.yield() }
        StreamingMockURLProtocol.onSlowStop = { slowStopped.yield() }
        defer {
            StreamingMockURLProtocol.onSlowStart = nil
            StreamingMockURLProtocol.onSlowStop = nil
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StreamingMockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let service = DiscoveryService(client: NetdataClient(session: session))

        let probeTask = Task {
            await service.probe([fastURL, slowURL]) { candidate in
                fastYielded.yield(candidate)
            }
        }

        var fastIterator = fastYieldedStream.makeAsyncIterator()
        let next = await fastIterator.next()
        let first = try #require(next)
        #expect(first.baseURL == fastURL)

        var startedIterator = slowStartedStream.makeAsyncIterator()
        _ = await startedIterator.next()

        probeTask.cancel()
        var stoppedIterator = slowStoppedStream.makeAsyncIterator()
        _ = await stoppedIterator.next()
        await probeTask.value
    }
}

private final class StreamingMockURLProtocol: URLProtocol {
    nonisolated(unsafe) static var onSlowStart: (@Sendable () -> Void)?
    nonisolated(unsafe) static var onSlowStop: (@Sendable () -> Void)?

    override static func canInit(with _: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        if url.host == "slow" {
            Self.onSlowStart?()
            return
        }
        let body = Data(
            #"{"nodes":[{"mg":"fast-mg","nm":"fast","state":"reachable","labels":{}}]}"#.utf8
        )
        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        if request.url?.host == "slow" {
            Self.onSlowStop?()
        }
    }
}
