import CFNetwork
import Darwin
import Foundation
import Network

final class T3LocalTransport: @unchecked Sendable {
    private let server: T3LocalServer
    private let request: Data
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "com.mobilyze.pressuremon.t3-local")
    private let idle: DispatchSourceTimer
    private let answers = AsyncThrowingStream<Data, Error>.makeStream()
    private var peerIsProven = false
    private var received = Data()

    static func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let server = try T3Discovery.runningServer()
        guard let url = request.url, T3HTTP.origin(of: url) == T3HTTP.origin(of: server.endpoint)
        else { throw T3Error.mismatch }
        let transport = T3LocalTransport(server, serialized(request, for: url))
        for try await answer in transport.answers.stream {
            return try response(to: url, in: answer)
        }
        throw CancellationError()
    }

    private init(_ server: T3LocalServer, _ request: Data) {
        self.server = server
        self.request = request
        let parameters = NWParameters.tcp
        parameters.preferNoProxies = true
        connection = NWConnection(to: .url(server.endpoint), using: parameters)
        idle = DispatchSource.makeTimerSource(queue: queue)
        answers.continuation.onTermination = { [connection, idle] _ in
            idle.cancel()
            connection.stateUpdateHandler = nil
            connection.forceCancel()
        }
        idle.setEventHandler { [answers] in
            answers.continuation.finish(throwing: T3Error.unreachable)
        }
        connection.stateUpdateHandler = { [self] state in
            switch state {
            case .ready:
                receive()
                sendOnceAccepted()
            case .waiting, .failed:
                answers.continuation.finish(throwing: T3Error.unreachable)
            default: break
            }
        }
        restartIdleTimer()
        idle.activate()
        connection.start(queue: queue)
    }

    private func restartIdleTimer() {
        idle.schedule(
            deadline: .now() + URLSessionConfiguration.default.timeoutIntervalForRequest
        )
    }

    private func sendOnceAccepted() {
        guard connection.state == .ready, let path = connection.currentPath,
              let local = SocketAddress(path.localEndpoint),
              let remote = SocketAddress(path.remoteEndpoint) else { return }
        let isAccepted = server.holdsConnection(local: remote, foreign: local)
        guard server.isRunning else {
            return answers.continuation.finish(throwing: T3Error.stopped)
        }
        guard isAccepted else {
            return queue.asyncAfter(
                deadline: .now() + .milliseconds(10), execute: sendOnceAccepted
            )
        }
        peerIsProven = true
        restartIdleTimer()
        connection.send(content: request, completion: .idempotent)
    }

    private func receive() {
        connection.receive(
            minimumIncompleteLength: 1, maximumLength: 1 << 20
        ) { [self] data, _, isComplete, error in
            guard peerIsProven, error == nil else {
                return answers.continuation.finish(throwing: T3Error.unreachable)
            }
            if let data {
                received.append(data)
            }
            guard !isComplete else {
                answers.continuation.yield(received)
                return answers.continuation.finish()
            }
            restartIdleTimer()
            receive()
        }
    }

    private static func serialized(_ request: URLRequest, for url: URL) -> Data {
        let message = CFHTTPMessageCreateRequest(
            nil, (request.httpMethod ?? "GET") as CFString, url as CFURL, kCFHTTPVersion1_0
        ).takeRetainedValue()
        let body = request.httpBody ?? Data()
        let fields = (request.allHTTPHeaderFields ?? [:]).merging([
            "Host": String(T3HTTP.origin(of: url).dropFirst("http://".count)),
            "Content-Length": String(body.count),
        ]) { $1 }
        for (name, value) in fields {
            CFHTTPMessageSetHeaderFieldValue(message, name as CFString, value as CFString)
        }
        CFHTTPMessageSetBody(message, body as CFData)
        return CFHTTPMessageCopySerializedMessage(message)!.takeRetainedValue() as Data
    }

    private static func response(to url: URL, in answer: Data) throws -> (Data, HTTPURLResponse) {
        let message = CFHTTPMessageCreateEmpty(nil, false).takeRetainedValue()
        guard let end = answer.firstRange(of: Data("\r\n\r\n".utf8))?.upperBound,
              answer[..<end].withUnsafeBytes({
                  CFHTTPMessageAppendBytes(
                      message, $0.bindMemory(to: UInt8.self).baseAddress!, $0.count
                  )
              }), CFHTTPMessageIsHeaderComplete(message),
              let response = HTTPURLResponse(
                  url: url, statusCode: CFHTTPMessageGetResponseStatusCode(message),
                  httpVersion: nil,
                  headerFields: CFHTTPMessageCopyAllHeaderFields(message)?
                      .takeRetainedValue() as? [String: String]
              ), answer[end...].count >= response.expectedContentLength
        else { throw T3Error.invalidResponse }
        return (answer[end...], response)
    }
}

struct T3LocalServer {
    let endpoint: URL
    let processID: Int32
    let recordedStart: Date

    var isRunning: Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(processID, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_status != SZOMB else { return false }
        return Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec)
            + TimeInterval(info.pbi_start_tvusec) / 1_000_000) <= recordedStart
    }

    fileprivate func holdsConnection(local: SocketAddress, foreign: SocketAddress) -> Bool {
        let stride = MemoryLayout<proc_fdinfo>.stride
        let needed = proc_pidinfo(processID, PROC_PIDLISTFDS, 0, nil, 0)
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride)
        let used = proc_pidinfo(processID, PROC_PIDLISTFDS, 0, &descriptors, needed)
        return descriptors.prefix(Int(used) / stride).contains { descriptor in
            guard descriptor.proc_fdtype == PROX_FDTYPE_SOCKET else { return false }
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(
                processID, descriptor.proc_fd, PROC_PIDFDSOCKETINFO, &info, size
            ) == size, info.psi.soi_kind == SOCKINFO_TCP else { return false }
            let socket = info.psi.soi_proto.pri_tcp.tcpsi_ini
            return info.psi.soi_proto.pri_tcp.tcpsi_state == TSI_S_ESTABLISHED
                && SocketAddress(socket.insi_laddr, socket.insi_lport, in: socket) == local
                && SocketAddress(socket.insi_faddr, socket.insi_fport, in: socket) == foreign
        }
    }
}

private struct SocketAddress: Equatable {
    private static let mappedIPv4Prefix = Data(repeating: 0, count: 10) + [0xFF, 0xFF]
    private let address: Data
    private let port: UInt16

    init?(_ endpoint: NWEndpoint?) {
        guard case let .hostPort(host, port) = endpoint else { return nil }
        switch host {
        case let .ipv4(address): self.address = Self.mappedIPv4Prefix + address.rawValue
        case let .ipv6(address): self.address = address.rawValue
        default: return nil
        }
        self.port = port.rawValue
    }

    init(_ address: some Any, _ port: Int32, in socket: in_sockinfo) {
        let bytes = withUnsafeBytes(of: address) { Data($0) }
        let isIPv4 = Int32(socket.insi_vflag) & INI_IPV4 != 0
        self.address = isIPv4 ? Self.mappedIPv4Prefix + bytes.suffix(4) : bytes
        self.port = UInt16(bigEndian: UInt16(truncatingIfNeeded: port))
    }
}
