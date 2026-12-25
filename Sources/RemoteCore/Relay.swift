import Foundation
import CryptoKit

/// The relay lets a phone reach its Mac away from home. It only moves bytes: the phone and Mac still run
/// their own encrypted handshake inside, and the phone still checks the Mac's key. See relay/src/index.ts.
public enum RelayRoom {
    /// One room per Mac, named after its key, so only that Mac can host it.
    public static func id(for macKey: Data) -> String { Base64URL.encode(Data(SHA256.hash(data: macKey).prefix(16))) }
}

public enum RelayAuth {
    public static func message(room: String, nonce: String) -> Data { Data("tether-relay-v1:\(room):\(nonce)".utf8) }
    public static func sign(room: String, nonce: String, identity: IdentityKey) throws -> Data {
        try identity.privateKey.signature(for: message(room: room, nonce: nonce))
    }
}

public enum RelayURL {
    /// A relay address people can type: `relay.example.com`, `https://…` or `wss://…` all become `wss://host[:port]`.
    /// Plain `ws://` is only allowed to this computer (for development). Anything with a path, query or login is refused.
    public static func check(_ raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        guard !s.isEmpty else { return nil }
        if !s.contains("://") { s = "wss://" + s }
        guard var c = URLComponents(string: s), let host = c.host, !host.isEmpty,
              c.user == nil, c.password == nil, c.query == nil, c.fragment == nil, c.path.isEmpty else { return nil }
        switch c.scheme?.lowercased() {
        case "wss", "https": c.scheme = "wss"
        case "ws": guard ["localhost", "127.0.0.1", "::1"].contains(host.lowercased()) else { return nil }
        default: return nil
        }
        return c.url
    }

    public static func phone(_ base: URL, room: String) -> URL { endpoint(base, "phone", [("room", room)]) }
    public static func mac(_ base: URL, room: String, token: String?) -> URL {
        endpoint(base, "mac", [("room", room)] + (token.map { [("token", $0)] } ?? []))
    }
    public static func accept(_ base: URL, room: String, session: String) -> URL {
        endpoint(base, "accept", [("room", room), ("session", session)])
    }

    private static func endpoint(_ base: URL, _ name: String, _ items: [(String, String)]) -> URL {
        var c = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        c.path = "/v1/" + name
        // Encode strictly: a token may contain & or = and must arrive unchanged.
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        c.percentEncodedQuery = items.map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: allowed)!)" }.joined(separator: "&")
        return c.url!
    }
}
