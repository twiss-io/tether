import Foundation
@preconcurrency import Network

public let bonjourServiceType = "_tethermac._tcp"

/// Listens for WebSocket connections, optionally advertising over Bonjour.
public final class WebSocketServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "ws.server")
    public let newConnections: AsyncStream<WebSocketConnection>
    private let continuation: AsyncStream<WebSocketConnection>.Continuation
    private let ready = ReadyGate()

    public init(port: UInt16?, bonjourName: String?) throws {
        let params = webSocketParameters()
        params.allowLocalEndpointReuse = true
        if let port, let p = NWEndpoint.Port(rawValue: port) {
            listener = try NWListener(using: params, on: p)
        } else {
            listener = try NWListener(using: params)
        }
        if let bonjourName { listener.service = NWListener.Service(name: bonjourName, type: bonjourServiceType) }
        (newConnections, continuation) = AsyncStream.makeStream(of: WebSocketConnection.self)
        let cont = continuation, gate = ready, q = queue
        listener.newConnectionHandler = { conn in
            let ws = WebSocketConnection(conn)
            Task {
                do { try await ws.start(); cont.yield(ws) } catch { ws.close() }
            }
            _ = q
        }
        listener.stateUpdateHandler = { [listener] state in
            switch state {
            case .ready: gate.open(.success(listener.port?.rawValue ?? 0))
            case .failed(let e): gate.open(.failure(TransportError.failed("\(e)")))
            case .cancelled: gate.open(.failure(TransportError.closed)); cont.finish()
            default: break
            }
        }
        listener.start(queue: queue)
    }

    public var port: UInt16 { get async throws { try await ready.wait() } }

    public func stop() { listener.cancel(); continuation.finish() }
}

/// A value that becomes available once; waiters before and after both get it.
final class ReadyGate: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<UInt16, Error>?
    private var waiters: [CheckedContinuation<UInt16, Error>] = []

    func open(_ r: Result<UInt16, Error>) {
        lock.lock()
        guard result == nil else { lock.unlock(); return }
        result = r
        let w = waiters; waiters = []
        lock.unlock()
        w.forEach { $0.resume(with: r) }
    }

    func wait() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { cont in
            lock.lock()
            if let result { lock.unlock(); cont.resume(with: result) } else { waiters.append(cont); lock.unlock() }
        }
    }
}
