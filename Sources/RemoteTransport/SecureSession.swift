import Foundation
import RemoteCore

/// The server's reply in the handshake: its hello plus its signature over the transcript.
struct ServerHello: Codable, Sendable {
    var hello: HandshakeHello
    var proof: HandshakeProof
}

/// An encrypted, mutually authenticated session over a WebSocket.
/// 1. client → hello  2. server → hello + signed transcript  3. client → sealed signed transcript.
/// Neither side returns a session until the other's proof verifies.
public actor SecureSession {
    public nonisolated let peerIdentity: Data
    public nonisolated let connection: WebSocketConnection
    private var channel: SecureChannel

    init(connection: WebSocketConnection, channel: SecureChannel, peerIdentity: Data) {
        self.connection = connection; self.channel = channel; self.peerIdentity = peerIdentity
    }

    public static func accept(_ c: WebSocketConnection, identity: IdentityKey) async throws -> SecureSession {
        do {
            let peer = try WireCodec.decode(HandshakeHello.self, from: try await c.receive())
            let mine = Handshake.begin(role: .server, identity: identity)
            let derived = try Handshake.derive(mine, peer: peer, expectedPeerIdentity: nil)
            try await c.send(WireCodec.encode(ServerHello(hello: mine.hello, proof: derived.proof())))
            var channel = derived.channel
            let proof = try WireCodec.decode(HandshakeProof.self, from: try channel.open(try await c.receive()))
            try derived.verify(proof)
            return SecureSession(connection: c, channel: channel, peerIdentity: derived.peerIdentity)
        } catch { c.close(); throw error }
    }

    public static func open(_ c: WebSocketConnection, identity: IdentityKey, expectedServerKey: Data) async throws -> SecureSession {
        do {
            let mine = Handshake.begin(role: .client, identity: identity)
            try await c.send(WireCodec.encode(mine.hello))
            let reply = try WireCodec.decode(ServerHello.self, from: try await c.receive())
            let derived = try Handshake.derive(mine, peer: reply.hello, expectedPeerIdentity: expectedServerKey)
            try derived.verify(reply.proof)
            var channel = derived.channel
            try await c.send(channel.seal(WireCodec.encode(derived.proof())))
            return SecureSession(connection: c, channel: channel, peerIdentity: derived.peerIdentity)
        } catch { c.close(); throw error }
    }

    /// Seals and hands the frame to the connection without leaving the actor, so counters go out in order.
    public func send(_ frame: Frame) async throws {
        let sealed = try channel.seal(frame.encode())
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.enqueue(sealed) { err in if let err { cont.resume(throwing: err) } else { cont.resume() } }
        }
    }

    public func send<T: Encodable & Sendable>(_ message: T) async throws {
        try await send(.json(WireCodec.encode(message)))
    }

    public func receive() async throws -> Frame {
        let data = try await connection.receive()
        return try Frame.decode(channel.open(data))
    }

    public nonisolated func close() { connection.close() }
}
