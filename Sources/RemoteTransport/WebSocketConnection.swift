import Foundation
@preconcurrency import Network

public enum TransportError: Error, Equatable {
    case closed, failed(String), notReady
}

func webSocketParameters(tls: Bool = false) -> NWParameters {
    let ws = NWProtocolWebSocket.Options()
    ws.autoReplyPing = true
    ws.maximumMessageSize = 16 * 1024 * 1024
    let params = tls ? NWParameters(tls: .init(), tcp: .init()) : NWParameters.tcp
    params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
    return params
}

/// One WebSocket connection carrying binary messages.
public final class WebSocketConnection: @unchecked Sendable {
    let connection: NWConnection
    private let queue = DispatchQueue(label: "ws.connection")

    init(_ connection: NWConnection) { self.connection = connection }

    /// The peer's IP address as text, without port (IPv6 may include a `%zone`).
    public var remoteHost: String? {
        if case .hostPort(let host, _) = connection.currentPath?.remoteEndpoint ?? connection.endpoint {
            switch host {
            case .ipv4(let a): return "\(a)"
            case .ipv6(let a): return "\(a)"
            case .name(let n, _): return n
            @unknown default: return nil
            }
        }
        return nil
    }

    /// Connects to exactly this IP address: it must parse as an IPv4 or IPv6 address before it goes into the URL,
    /// so no names, credentials or paths can sneak in through the host.
    public static func connect(host: String, port: UInt16, timeout: Double = 8) async throws -> WebSocketConnection {
        let authority: String
        if IPv4Address(host) != nil, !host.contains("%") {
            authority = host
        } else if IPv6Address(host) != nil {
            authority = "[" + host.replacingOccurrences(of: "%", with: "%25") + "]"
        } else {
            throw TransportError.failed("bad address")
        }
        guard let url = URL(string: "ws://\(authority):\(port)/") else { throw TransportError.failed("bad address") }
        return try await connect(endpoint: .url(url), timeout: timeout)
    }

    /// Connects to a relay address (`wss://…`, or `ws://` to this computer). Callers check the URL with `RelayURL` first.
    public static func connect(url: URL, timeout: Double = 8) async throws -> WebSocketConnection {
        guard let scheme = url.scheme?.lowercased(), scheme == "wss" || scheme == "ws" else { throw TransportError.failed("bad address") }
        return try await connect(endpoint: .url(url), tls: scheme == "wss", timeout: timeout)
    }

    public static func connect(endpoint: NWEndpoint, tls: Bool = false, timeout: Double = 8) async throws -> WebSocketConnection {
        let c = WebSocketConnection(NWConnection(to: endpoint, using: webSocketParameters(tls: tls)))
        // Never wait on a silent address for long, and leave nothing half-open behind.
        let deadline = Task { try await Task.sleep(for: .seconds(timeout)); c.close() }
        defer { deadline.cancel() }
        do { try await c.start() } catch { c.close(); throw error }
        return c
    }

    /// Waits for the connection to become ready (used for both outgoing and accepted connections).
    func start() async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let once = Once()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: once.run { cont.resume() }
                case .failed(let e): once.run { cont.resume(throwing: TransportError.failed("\(e)")) }
                case .cancelled: once.run { cont.resume(throwing: TransportError.closed) }
                case .waiting(let e): once.run { cont.resume(throwing: TransportError.failed("\(e)")) }
                default: break
                }
            }
            connection.start(queue: queue)
        }
    }

    public func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            enqueue(data) { err in if let err { cont.resume(throwing: err) } else { cont.resume() } }
        }
    }

    /// Hands data to the connection right now (in call order), reporting completion later.
    public func enqueue(_ data: Data, completion: @escaping @Sendable (Error?) -> Void) {
        let meta = NWProtocolWebSocket.Metadata(opcode: .binary)
        let ctx = NWConnection.ContentContext(identifier: "msg", metadata: [meta])
        connection.send(content: data, contentContext: ctx, isComplete: true, completion: .contentProcessed { err in
            completion(err.map { TransportError.failed("\($0)") })
        })
    }

    public func receive() async throws -> Data {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
            connection.receiveMessage { data, context, _, error in
                if let error { cont.resume(throwing: TransportError.failed("\(error)")); return }
                if let meta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata,
                   meta.opcode == .close {
                    cont.resume(throwing: TransportError.closed); return
                }
                guard let data else { cont.resume(throwing: TransportError.closed); return }
                cont.resume(returning: data)
            }
        }
    }

    public func close() { connection.cancel() }
}

/// Runs a closure at most once (continuations must resume exactly once).
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func run(_ f: () -> Void) {
        lock.lock(); defer { lock.unlock() }
        guard !done else { return }
        done = true
        f()
    }
}
