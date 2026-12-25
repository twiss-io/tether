import Foundation
import RemoteCore

/// The Mac's side of the relay: stays signed in to its room and hands over each phone that arrives,
/// as an ordinary connection that still has to pass the usual handshake. Protocol: relay/src/index.ts.
public final class RelayHost: @unchecked Sendable {
    public enum State: Equatable, Sendable {
        case off, connecting, online
        /// Couldn't reach the relay, or it turned this Mac away (wrong password, or not this Mac's room).
        case unreachable
    }

    /// Phones arriving through the relay. Ends when the host stops.
    public let connections: AsyncStream<WebSocketConnection>
    private let continuation: AsyncStream<WebSocketConnection>.Continuation
    private let relay: URL, token: String?, identity: IdentityKey
    private let lock = NSLock()
    private var _state: State = .off
    private var task: Task<Void, Never>?
    private var control: WebSocketConnection?
    private var lastHeard = Date()
    /// Phones handed over, so stopping the relay cuts them off too.
    private var handed: [Handed] = []
    private struct Handed { weak var connection: WebSocketConnection? }
    private let onChange: (@Sendable (State) -> Void)?

    public init(relay: URL, token: String?, identity: IdentityKey, onChange: (@Sendable (State) -> Void)? = nil) {
        self.relay = relay; self.token = token.flatMap { $0.isEmpty ? nil : $0 }; self.identity = identity; self.onChange = onChange
        (connections, continuation) = AsyncStream.makeStream(of: WebSocketConnection.self)
    }

    public var state: State { lock.withLock { _state } }

    public func start() {
        lock.withLock {
            guard task == nil else { return }
            task = Task.detached { [weak self] in await self?.run() }
        }
    }

    public func stop() {
        let (t, open) = lock.withLock { () -> (Task<Void, Never>?, [WebSocketConnection]) in
            defer { task = nil; control = nil; handed = [] }
            return (task, handed.compactMap(\.connection) + [control].compactMap { $0 })
        }
        t?.cancel(); open.forEach { $0.close() }
        set(.off)
        continuation.finish()
    }

    private func set(_ s: State) {
        let changed = lock.withLock { () -> Bool in
            guard s == .off || task != nil else { return false }   // stopped: a late update doesn't bring it back
            defer { _state = s }
            return _state != s
        }
        if changed { onChange?(s) }
    }

    private struct Control: Codable { var t: String; var nonce: String?; var session: String?; var key: String?; var sig: String? }

    private func run() async {
        let room = RelayRoom.id(for: identity.publicKeyData)
        var wait = 1.0
        while !Task.isCancelled {
            if state != .unreachable { set(.connecting) }
            do {
                let c = try await WebSocketConnection.connect(url: RelayURL.mac(relay, room: room, token: token))
                lock.withLock { control = c; lastHeard = Date() }
                if Task.isCancelled { c.close(); return }
                try await host(on: c, room: room) { wait = 1 }
            } catch {}
            if Task.isCancelled { return }
            set(.unreachable)
            try? await Task.sleep(for: .seconds(wait))
            wait = min(wait * 2, 30)
        }
    }

    /// Signs in, then waits for phones until the socket closes.
    private func host(on c: WebSocketConnection, room: String, online: () -> Void) async throws {
        // Anything silent for too long (sign-in or later) is treated as gone, so the loop reconnects.
        let watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(5))
                guard let self else { return }
                let quiet = Date().timeIntervalSince(self.lock.withLock { self.lastHeard })
                if quiet > (self.state == .online ? 70 : 12) { c.close(); return }
            }
        }
        defer { watchdog.cancel(); c.close() }

        let challenge = try read(try await c.receive())
        guard challenge.t == "challenge", let nonce = challenge.nonce else { throw TransportError.failed("no challenge") }
        let sig = try RelayAuth.sign(room: room, nonce: nonce, identity: identity)
        try await c.send(JSONEncoder().encode(Control(t: "auth", key: Base64URL.encode(identity.publicKeyData), sig: Base64URL.encode(sig))))
        guard try read(try await c.receive()).t == "ok" else { throw TransportError.failed("refused") }
        set(.online)
        online()

        let pinger = Task {
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(25))
                try await c.send(JSONEncoder().encode(Control(t: "ping")))
            }
        }
        defer { pinger.cancel() }
        while true {
            let m = try read(try await c.receive())
            if m.t == "incoming", let session = m.session {
                let url = RelayURL.accept(relay, room: room, session: session)
                Task { [weak self] in
                    guard let phone = try? await WebSocketConnection.connect(url: url) else { return }
                    if self?.hand(over: phone) != true { phone.close() }   // turned off meanwhile
                }
            }
        }
    }

    private func hand(over phone: WebSocketConnection) -> Bool {
        lock.withLock {
            guard task != nil else { return false }
            handed.removeAll { $0.connection == nil }
            handed.append(Handed(connection: phone))
            continuation.yield(phone)
            return true
        }
    }

    private func read(_ d: Data) throws -> Control {
        lock.withLock { lastHeard = Date() }
        return try JSONDecoder().decode(Control.self, from: d)
    }
}

/// The phone's side: a connection to its Mac through the relay. Fails if the Mac isn't hosting right now.
public enum RelayDial {
    public static func connect(relay: URL, macKey: Data, timeout: Double = 8) async throws -> WebSocketConnection {
        try await WebSocketConnection.connect(url: RelayURL.phone(relay, room: RelayRoom.id(for: macKey)), timeout: timeout)
    }
}
