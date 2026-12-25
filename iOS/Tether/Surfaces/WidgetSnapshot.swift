import Foundation
import Security

/// Only aggregate state moves across the app/extension boundary. Neither target
/// grants access to its default keychain group or pairing credentials.
struct WidgetSnapshot: Codable, Equatable, Sendable {
    let checked: Date
    let connected: Bool
    let waiting: Bool
    let running: Int
    let completed: Int

    var summary: String {
        if !connected { return "Mac unavailable" }
        if waiting { return "Needs your answer" }
        if running > 0 { return running == 1 ? "1 task running" : "\(running) tasks running" }
        return completed > 0 ? "Connected · \(completed) done today" : "Mac connected"
    }

    private static var query: [String: Any]? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "TetherWidgetGroup") as? String,
              !group.contains("$"), group.hasSuffix(".io.tethermac.widget-status") else { return nil }
        return [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "io.tethermac.widget-status",
                kSecAttrAccount as String: "latest", kSecAttrAccessGroup as String: group]
    }

    static func read() -> WidgetSnapshot? {
        guard var q = query else { return nil }
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    #if !TETHER_WIDGETS
    static func save(_ value: Self?) -> Bool {
        guard var q = query else { return false }
        guard let value else { return SecItemDelete(q as CFDictionary) == errSecSuccess }
        guard let data = try? JSONEncoder().encode(value) else { return false }
        let update = [kSecValueData as String: data]
        let result = SecItemUpdate(q as CFDictionary, update as CFDictionary)
        if result != errSecItemNotFound { return result == errSecSuccess }
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        q[kSecValueData as String] = data
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
    #endif
}
