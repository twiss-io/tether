import Foundation
import CryptoKit

public enum Role: UInt8, Codable, Sendable { case client = 1, server = 2 }

public enum CryptoError: Error, Equatable {
    case badSignature, unexpectedIdentity, sameRole, replay, malformed
}

/// First message each side sends, in the clear: long-term identity key and a fresh ephemeral key.
public struct HandshakeHello: Codable, Sendable, Equatable {
    public var role: Role
    public var identityKey: Data
    public var ephemeralKey: Data
}

/// A signature over the whole handshake transcript. The client's is sent sealed, so it also confirms the keys.
public struct HandshakeProof: Codable, Sendable, Equatable {
    public var signature: Data
}

public struct PendingHandshake: Sendable {
    public let hello: HandshakeHello
    public let ephemeral: Curve25519.KeyAgreement.PrivateKey
    public let identity: IdentityKey
}

/// Keys agreed, peer not yet proven. Exchange proofs before trusting the peer or sending it data.
public struct DerivedHandshake: Sendable {
    public let channel: SecureChannel
    /// "AR2" || client identity || server identity || client ephemeral || server ephemeral
    public let transcript: Data
    public let myRole: Role
    public let identity: IdentityKey
    public let peerIdentity: Data

    public init(channel: SecureChannel, transcript: Data, myRole: Role, identity: IdentityKey, peerIdentity: Data) {
        self.channel = channel; self.transcript = transcript; self.myRole = myRole
        self.identity = identity; self.peerIdentity = peerIdentity
    }

    static func signed(_ transcript: Data, by role: Role) -> Data { transcript + Data([role.rawValue]) }

    public func proof() throws -> HandshakeProof {
        HandshakeProof(signature: try identity.privateKey.signature(for: Self.signed(transcript, by: myRole)))
    }

    /// Checks the peer signed this exact transcript, in its own role, with the identity it claimed.
    public func verify(_ proof: HandshakeProof) throws {
        let peerRole: Role = myRole == .client ? .server : .client
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: peerIdentity),
              key.isValidSignature(proof.signature, for: Self.signed(transcript, by: peerRole))
        else { throw CryptoError.badSignature }
    }
}

public enum Handshake {
    public static func begin(role: Role, identity: IdentityKey) -> PendingHandshake {
        let eph = Curve25519.KeyAgreement.PrivateKey()
        return PendingHandshake(hello: HandshakeHello(role: role, identityKey: identity.publicKeyData,
                                                      ephemeralKey: eph.publicKey.rawRepresentation),
                                ephemeral: eph, identity: identity)
    }

    /// Derives one key per direction from the ephemeral keys and the full transcript (both identities included).
    public static func derive(_ mine: PendingHandshake, peer: HandshakeHello, expectedPeerIdentity: Data?) throws -> DerivedHandshake {
        guard peer.role != mine.hello.role else { throw CryptoError.sameRole }
        if let expectedPeerIdentity, expectedPeerIdentity != peer.identityKey { throw CryptoError.unexpectedIdentity }
        guard (try? Curve25519.Signing.PublicKey(rawRepresentation: peer.identityKey)) != nil,
              let peerEph = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: peer.ephemeralKey)
        else { throw CryptoError.malformed }
        let (client, server) = mine.hello.role == .client ? (mine.hello, peer) : (peer, mine.hello)
        var transcript = Data("AR2".utf8)
        transcript += client.identityKey + server.identityKey + client.ephemeralKey + server.ephemeralKey
        let shared = try mine.ephemeral.sharedSecretFromKeyAgreement(with: peerEph)
        let salt = Data(SHA256.hash(data: transcript))
        let c2s = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt, sharedInfo: Data("AR2 c2s".utf8), outputByteCount: 32)
        let s2c = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt, sharedInfo: Data("AR2 s2c".utf8), outputByteCount: 32)
        let channel = mine.hello.role == .client ? SecureChannel(sendKey: c2s, receiveKey: s2c) : SecureChannel(sendKey: s2c, receiveKey: c2s)
        return DerivedHandshake(channel: channel, transcript: transcript, myRole: mine.hello.role,
                                identity: mine.identity, peerIdentity: peer.identityKey)
    }
}
