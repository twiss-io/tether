import Foundation
import Testing
import RemoteCore
@testable import RemoteTransport

private func startServer() async throws -> (WebSocketServer, UInt16) {
    let server = try WebSocketServer(port: nil, bonjourName: nil)
    return (server, try await server.port)
}

@Test(.timeLimit(.minutes(1))) func secureRoundTrip() async throws {
    let serverId = IdentityKey.generate(), clientId = IdentityKey.generate()
    let (server, port) = try await startServer()
    defer { server.stop() }
    async let serverSide: SecureSession = {
        for await c in server.newConnections { return try await SecureSession.accept(c, identity: serverId) }
        throw CancellationError()
    }()
    let conn = try await WebSocketConnection.connect(host: "127.0.0.1", port: port)
    let client = try await SecureSession.open(conn, identity: clientId, expectedServerKey: serverId.publicKeyData)
    let srv = try await serverSide

    try await client.send(ClientMessage.ping)
    guard case .json(let d) = try await srv.receive() else { Issue.record("expected json"); return }
    #expect(try WireCodec.decode(ClientMessage.self, from: d) == .ping)

    let big = Data((0..<2_000_000).map { UInt8($0 & 0xFF) })
    let frame = Frame.video(VideoFrame(seq: 1, isKeyframe: true, ptsMicros: 5, data: big))
    try await srv.send(frame)
    #expect(try await client.receive() == frame)
}

@Test(.timeLimit(.minutes(1))) func pinnedKeyMismatchFails() async throws {
    let serverId = IdentityKey.generate()
    let (server, port) = try await startServer()
    defer { server.stop() }
    Task { for await c in server.newConnections { _ = try? await SecureSession.accept(c, identity: serverId) } }
    let conn = try await WebSocketConnection.connect(host: "127.0.0.1", port: port)
    await #expect(throws: (any Error).self) {
        _ = try await SecureSession.open(conn, identity: .generate(), expectedServerKey: IdentityKey.generate().publicKeyData)
    }
}

@Test(.timeLimit(.minutes(1))) func serverSeesClientIdentityAndHost() async throws {
    let serverId = IdentityKey.generate(), clientId = IdentityKey.generate()
    let (server, port) = try await startServer()
    defer { server.stop() }
    async let accepted: (Data, String?) = {
        for await c in server.newConnections {
            let s = try await SecureSession.accept(c, identity: serverId)
            return (s.peerIdentity, c.remoteHost)
        }
        throw CancellationError()
    }()
    let conn = try await WebSocketConnection.connect(host: "127.0.0.1", port: port)
    _ = try await SecureSession.open(conn, identity: clientId, expectedServerKey: serverId.publicKeyData)
    let (peer, host) = try await accepted
    #expect(peer == clientId.publicKeyData)
    #expect(host == "127.0.0.1")
}

@Test(.timeLimit(.minutes(1))) func concurrentSendsArriveInOrderWithoutTrippingReplayChecks() async throws {
    let serverId = IdentityKey.generate(), clientId = IdentityKey.generate()
    let (server, port) = try await startServer()
    defer { server.stop() }
    async let serverSide: SecureSession = {
        for await c in server.newConnections { return try await SecureSession.accept(c, identity: serverId) }
        throw CancellationError()
    }()
    let conn = try await WebSocketConnection.connect(host: "127.0.0.1", port: port)
    let client = try await SecureSession.open(conn, identity: clientId, expectedServerKey: serverId.publicKeyData)
    let srv = try await serverSide
    await withTaskGroup(of: Void.self) { g in
        for i in 0..<200 { g.addTask { try? await srv.send(.video(VideoFrame(seq: UInt32(i), isKeyframe: false, ptsMicros: 0, data: Data(count: 2000)))) } }
    }
    for _ in 0..<200 { _ = try await client.receive() }   // a reordered counter would throw .replay here
}
