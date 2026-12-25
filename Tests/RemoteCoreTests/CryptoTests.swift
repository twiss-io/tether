import Foundation
import Testing
@testable import RemoteCore

/// Runs the full three-step handshake in memory and returns both channels.
private func handshake(client cid: IdentityKey = .generate(), server sid: IdentityKey = .generate()) throws
    -> (client: SecureChannel, server: SecureChannel) {
    let c = Handshake.begin(role: .client, identity: cid)
    let s = Handshake.begin(role: .server, identity: sid)
    let sd = try Handshake.derive(s, peer: c.hello, expectedPeerIdentity: nil)
    let cd = try Handshake.derive(c, peer: s.hello, expectedPeerIdentity: sid.publicKeyData)
    try cd.verify(sd.proof())
    try sd.verify(cd.proof())
    return (cd.channel, sd.channel)
}

@Test func clientAndServerTalk() throws {
    var (c, s) = try handshake()
    #expect(try s.open(c.seal(Data("hello".utf8))) == Data("hello".utf8))
    #expect(try c.open(s.seal(Data("back".utf8))) == Data("back".utf8))
    #expect(try s.open(c.seal(Data("again".utf8))) == Data("again".utf8))
}

@Test func rejectsWrongPinnedServer() throws {
    let c = Handshake.begin(role: .client, identity: .generate())
    let s = Handshake.begin(role: .server, identity: .generate())
    #expect(throws: CryptoError.unexpectedIdentity) {
        try Handshake.derive(c, peer: s.hello, expectedPeerIdentity: IdentityKey.generate().publicKeyData)
    }
}

@Test func rejectsProofFromAnotherKey() throws {
    let c = Handshake.begin(role: .client, identity: .generate())
    let s = Handshake.begin(role: .server, identity: .generate())
    let sd = try Handshake.derive(s, peer: c.hello, expectedPeerIdentity: nil)
    let cd = try Handshake.derive(c, peer: s.hello, expectedPeerIdentity: nil)
    // An impostor signs the server's transcript with its own key.
    let impostor = DerivedHandshake(channel: sd.channel, transcript: sd.transcript, myRole: .server,
                                    identity: .generate(), peerIdentity: sd.peerIdentity)
    #expect(throws: CryptoError.badSignature) { try cd.verify(impostor.proof()) }
}

/// Unknown key-share: an attacker relays the client's ephemeral key under its own identity.
@Test func identityMisbindingFails() throws {
    let cid = IdentityKey.generate(), sid = IdentityKey.generate(), attacker = IdentityKey.generate()
    let c = Handshake.begin(role: .client, identity: cid)
    let s = Handshake.begin(role: .server, identity: sid)
    var relayed = c.hello
    relayed.identityKey = attacker.publicKeyData
    let sd = try Handshake.derive(s, peer: relayed, expectedPeerIdentity: nil)
    let cd = try Handshake.derive(c, peer: s.hello, expectedPeerIdentity: sid.publicKeyData)
    // The real client refuses the server's proof (it names the attacker, not the client)…
    #expect(throws: CryptoError.badSignature) { try cd.verify(sd.proof()) }
    // …and the two sides do not share keys, so nothing the client sends opens at the server.
    var cc = cd.channel, sc = sd.channel
    #expect(throws: (any Error).self) { try sc.open(cc.seal(Data("x".utf8))) }
}

@Test func proofIsNotReusableAcrossRoles() throws {
    let c = Handshake.begin(role: .client, identity: .generate())
    let s = Handshake.begin(role: .server, identity: .generate())
    let sd = try Handshake.derive(s, peer: c.hello, expectedPeerIdentity: nil)
    #expect(throws: CryptoError.badSignature) { try sd.verify(sd.proof()) }   // reflected back
}

@Test func rejectsReplay() throws {
    var (c, s) = try handshake()
    let m1 = try c.seal(Data("1".utf8)), m2 = try c.seal(Data("2".utf8))
    _ = try s.open(m1)
    #expect(throws: CryptoError.replay) { try s.open(m1) }
    _ = try s.open(m2)
    #expect(throws: CryptoError.replay) { try s.open(m1) }
}

@Test func rejectsTamper() throws {
    var (c, s) = try handshake()
    var bytes = [UInt8](try c.seal(Data("secret".utf8)))
    bytes[bytes.count - 1] ^= 1
    #expect(throws: (any Error).self) { try s.open(Data(bytes)) }
}

@Test func sameRoleRejected() throws {
    let a = Handshake.begin(role: .client, identity: .generate())
    let b = Handshake.begin(role: .client, identity: .generate())
    #expect(throws: CryptoError.sameRole) { try Handshake.derive(a, peer: b.hello, expectedPeerIdentity: nil) }
}

@Test func identityRoundTrip() throws {
    let k = IdentityKey.generate()
    let back = try IdentityKey(rawRepresentation: k.privateKey.rawRepresentation)
    #expect(back.publicKeyData == k.publicKeyData)
    let store = InMemoryIdentityStore()
    #expect(try store.loadOrCreate().publicKeyData == store.loadOrCreate().publicKeyData)
}
