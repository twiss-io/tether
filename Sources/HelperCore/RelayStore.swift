import Foundation
import RemoteCore
import Security

public protocol SecretStoring: AnyObject, Sendable { var value: String? { get set } }

/// One secret in the Keychain.
public final class KeychainSecret: SecretStoring, @unchecked Sendable {
    private let query: [String: Any]
    public init(service: String, account: String = "password") {
        query = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }
    public var value: String? {
        get {
            var out: CFTypeRef?
            guard SecItemCopyMatching(query.merging([kSecReturnData as String: true]) { $1 } as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
            return String(decoding: d, as: UTF8.self)
        }
        set {
            SecItemDelete(query as CFDictionary)
            guard let newValue else { return }
            SecItemAdd(query.merging([kSecValueData as String: Data(newValue.utf8), kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 } as CFDictionary, nil)
        }
    }
}

/// Where this Mac can be reached away from home: the person's own relay, or nowhere.
public final class RelayStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let secret: any SecretStoring
    public init(defaults: UserDefaults = .standard, secret: any SecretStoring = KeychainSecret(service: "io.tethermac.relay")) {
        self.defaults = defaults; self.secret = secret
    }

    public var url: URL? { defaults.string(forKey: "relay").flatMap(RelayURL.check) }
    /// What the relay asks Macs for, if it has a password. Only read when there's a relay.
    public var password: String? { url == nil ? nil : secret.value }

    /// False (and nothing changes) if the address isn't a safe relay address.
    /// A blank password keeps the saved one, but only for the same relay.
    public func save(address: String, password: String) -> Bool {
        guard let new = RelayURL.check(address) else { return false }
        let typed = password.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty { secret.value = typed } else if new != url { secret.value = nil }
        defaults.set(new.absoluteString, forKey: "relay")
        return true
    }

    public func turnOff() { secret.value = nil; defaults.removeObject(forKey: "relay") }
}
