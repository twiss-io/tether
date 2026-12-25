import Foundation

/// Only local-network, link-local, loopback and Tailscale addresses may connect.
public enum AddressFilter {
    public static func isAllowed(_ host: String) -> Bool {
        // A %zone is only valid on IPv6 link-local addresses, and only as letters and digits (e.g. %en0).
        let parts = host.split(separator: "%", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return false }
        if parts.count == 2 {
            guard parts[0].contains(":"), !parts[1].isEmpty, parts[1].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return false }
        }
        let bare = String(parts[0])
        var v4 = in_addr()
        if inet_pton(AF_INET, bare, &v4) == 1 {
            let a = UInt32(bigEndian: v4.s_addr)
            func inRange(_ base: UInt32, _ bits: UInt32) -> Bool { (a >> (32 - bits)) == (base >> (32 - bits)) }
            return inRange(0x7F00_0000, 8) || inRange(0x0A00_0000, 8) || inRange(0xAC10_0000, 12)
                || inRange(0xC0A8_0000, 16) || inRange(0xA9FE_0000, 16) || inRange(0x6440_0000, 10)
        }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, bare, &v6) == 1 {
            let b = withUnsafeBytes(of: v6) { Array($0) }
            if b[0..<15].allSatisfy({ $0 == 0 }) && b[15] == 1 { return true }   // ::1
            if b[0] == 0xFE && (b[1] & 0xC0) == 0x80 { return true }                // fe80::/10
            if b[0] == 0xFD { return true }                                          // fd00::/8
            return false
        }
        return false
    }
}
