import Foundation
import os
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
        StreamingMockURLProtocol.slowProbe.withLock {
            $0 = SlowProbeState(
                onSlowStart: { slowStarted.yield() },
                onSlowStop: { slowStopped.yield() }
            )
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StreamingMockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer {
            session.invalidateAndCancel()
            StreamingMockURLProtocol.slowProbe.withLock { $0 = SlowProbeState() }
        }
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

        #expect(!StreamingMockURLProtocol.isSlowStopped)
        probeTask.cancel()
        var stoppedIterator = slowStoppedStream.makeAsyncIterator()
        _ = await stoppedIterator.next()
        await probeTask.value
    }
}

private struct SlowProbeState {
    var onSlowStart: (@Sendable () -> Void)?
    var onSlowStop: (@Sendable () -> Void)?
    var slowStopped = false
}

private final class StreamingMockURLProtocol: URLProtocol {
    static let slowProbe = OSAllocatedUnfairLock(initialState: SlowProbeState())

    static var isSlowStopped: Bool {
        slowProbe.withLock { $0.slowStopped }
    }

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
            let onSlowStart = Self.slowProbe.withLock { $0.onSlowStart }
            onSlowStart?()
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
            let onSlowStop = Self.slowProbe.withLock { state in
                state.slowStopped = true
                return state.onSlowStop
            }
            onSlowStop?()
        }
    }
}
