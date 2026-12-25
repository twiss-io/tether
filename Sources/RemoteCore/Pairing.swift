import Foundation
import CryptoKit

/// What the Mac's pairing QR code carries.
public struct PairingPayload: Equatable, Sendable {
    public var macName: String
    public var host: String
    public var port: UInt16
    public var macKey: Data
    public var code: String

    public init(macName: String, host: String, port: UInt16, macKey: Data, code: String) {
        self.macName = macName; self.host = host; self.port = port; self.macKey = macKey; self.code = code
    }

    public var url: URL {
        var c = URLComponents()
        c.scheme = "tether"
        c.host = "pair"
        c.queryItems = [
            .init(name: "v", value: "1"), .init(name: "name", value: macName), .init(name: "host", value: host),
            .init(name: "port", value: String(port)), .init(name: "key", value: Base64URL.encode(macKey)),
            .init(name: "code", value: code),
        ]
        return c.url!
    }

    public init?(url: URL) {
        guard url.scheme == "tether", url.host == "pair",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        func v(_ n: String) -> String? { items.first { $0.name == n }?.value }
        guard v("v") == "1", let name = v("name"), let host = v("host"), let portS = v("port"), let port = UInt16(portS),
              let keyS = v("key"), let key = Base64URL.decode(keyS), let code = v("code"), !code.isEmpty else { return nil }
        self.init(macName: name, host: host, port: port, macKey: key, code: code)
    }
}

public enum Base64URL {
    public static func encode(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
    public static func decode(_ s: String) -> Data? {
        var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        return Data(base64Encoded: b)
    }
}

public enum PairingCode {
    public static func generate() -> String {
        var rng = SystemRandomNumberGenerator()   // cryptographically secure and cannot fail silently
        return Base64URL.encode(Data((0..<16).map { _ in UInt8.random(in: .min ... .max, using: &rng) }))
    }
}

/// A one-time pairing code that expires.
public struct PairingWindow: Sendable {
    private let code: String
    private let expires: Date
    private var used = false

    public init(code: String, opened: Date, lifetime: TimeInterval = 120) {
        self.code = code; self.expires = opened.addingTimeInterval(lifetime)
    }

    public mutating func consume(_ candidate: String, now: Date) -> Bool {
        // No lockout on wrong guesses: that would let anyone on the network block pairing, and a 128-bit code can't be guessed.
        guard !used, now <= expires, candidate == code else { return false }
        used = true
        return true
    }
}

/// Checks on a pairing link before the user confirms it.
public enum PairingCheck {
    public static func problem(host: String) -> String? {
        let clean = !host.contains(where: { "@/?#[] \\".contains($0) || $0.isWhitespace })
        return clean && AddressFilter.isAllowed(host) ? nil : "This pairing link points to \(host), which isn't on your local network. Only pair with a Mac on your own Wi-Fi or Tailscale."
    }

    /// A short code for the Mac's key, so you can compare it with the Mac's pairing window.
    public static func fingerprint(_ key: Data) -> String {
        let hex = SHA256.hash(data: key).prefix(8).map { String(format: "%02X", $0) }.joined()
        return stride(from: 0, to: 16, by: 4).map { i in
            String(hex[hex.index(hex.startIndex, offsetBy: i)..<hex.index(hex.startIndex, offsetBy: i + 4)])
        }.joined(separator: "-")
    }
}
