import Foundation
import CryptoKit
import Security

/// A device's long-term signing key. Its public half is what pairing pins.
public struct IdentityKey: Sendable {
    public let privateKey: Curve25519.Signing.PrivateKey
    public var publicKeyData: Data { privateKey.publicKey.rawRepresentation }

    public init(privateKey: Curve25519.Signing.PrivateKey) { self.privateKey = privateKey }
    public init(rawRepresentation: Data) throws { privateKey = try .init(rawRepresentation: rawRepresentation) }
    public static func generate() -> IdentityKey { IdentityKey(privateKey: .init()) }
}

public protocol IdentityStore: Sendable {
    func loadOrCreate() throws -> IdentityKey
}

public final class InMemoryIdentityStore: IdentityStore, @unchecked Sendable {
    private let lock = NSLock()
    private var key: IdentityKey?
    public init() {}
    public func loadOrCreate() throws -> IdentityKey {
        lock.lock(); defer { lock.unlock() }
        if let key { return key }
        let k = IdentityKey.generate(); key = k; return k
    }
}

public enum KeychainError: Error, Equatable { case status(OSStatus) }

/// Stores the identity as a generic password item, readable only on this device.
public final class KeychainIdentityStore: IdentityStore, @unchecked Sendable {
    private let service: String, account: String
    public init(service: String, account: String) { self.service = service; self.account = account }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    public func loadOrCreate() throws -> IdentityKey {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecSuccess, let data = out as? Data { return try IdentityKey(rawRepresentation: data) }
        guard status == errSecItemNotFound else { throw KeychainError.status(status) }
        let key = IdentityKey.generate()
        var add = query
        add[kSecValueData as String] = key.privateKey.rawRepresentation
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let s = SecItemAdd(add as CFDictionary, nil)
        guard s == errSecSuccess else { throw KeychainError.status(s) }
        return key
    }
}
