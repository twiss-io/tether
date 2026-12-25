import Foundation
import CryptoKit

/// ChaCha20-Poly1305 with a per-direction counter nonce. Wire format: 8-byte big-endian counter + ciphertext + tag.
public struct SecureChannel: Sendable {
    private let sendKey: SymmetricKey
    private let receiveKey: SymmetricKey
    private var sendCounter: UInt64 = 0
    private var lastReceived: UInt64?

    public init(sendKey: SymmetricKey, receiveKey: SymmetricKey) {
        self.sendKey = sendKey; self.receiveKey = receiveKey
    }

    private static func nonce(_ counter: UInt64) throws -> ChaChaPoly.Nonce {
        var bytes = [UInt8](repeating: 0, count: 4)
        bytes.append(contentsOf: withUnsafeBytes(of: counter.bigEndian, Array.init))
        return try ChaChaPoly.Nonce(data: bytes)
    }

    public mutating func seal(_ plaintext: Data) throws -> Data {
        let counter = sendCounter
        sendCounter += 1
        let box = try ChaChaPoly.seal(plaintext, using: sendKey, nonce: Self.nonce(counter))
        var out = Data(withUnsafeBytes(of: counter.bigEndian, Array.init))
        out.append(box.ciphertext); out.append(box.tag)
        return out
    }

    public mutating func open(_ sealed: Data) throws -> Data {
        let bytes = [UInt8](sealed)
        guard bytes.count >= 8 + 16 else { throw CryptoError.malformed }
        let counter = bytes[0..<8].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        if let last = lastReceived, counter <= last { throw CryptoError.replay }
        let box = try ChaChaPoly.SealedBox(nonce: Self.nonce(counter), ciphertext: Data(bytes[8..<(bytes.count - 16)]),
                                           tag: Data(bytes[(bytes.count - 16)...]))
        let plain = try ChaChaPoly.open(box, using: receiveKey)
        lastReceived = counter
        return plain
    }
}
