import Foundation
import Testing
@testable import RemoteClient
import RemoteCore

@Test func blankLinesCountTowardsLength() {
    let hidden = "ls\n\n\n\n\nrm -rf ~"
    #expect(ApprovalText.needsExpansion(hidden))
    #expect(!ApprovalText.needsExpansion("rm -rf build"))
    #expect(ApprovalText.needsExpansion(String(repeating: "a", count: 200)))
}

@Test func invisibleCharactersBecomeVisible() {
    #expect(ApprovalText.visible("a\u{1B}[2Kb") == "a␛[2Kb")
    #expect(ApprovalText.visible("x\ry") == "x␍y")
    #expect(ApprovalText.visible("tab\tok") == "tab\tok")
    #expect(ApprovalText.visible("zero\u{200B}width") == "zero⟨U+200B⟩width")
    #expect(ApprovalText.visible("rtl\u{202E}txt") == "rtl⟨U+202E⟩txt")
}

@Test func pairingLinksMustPointAtLocalAddresses() {
    #expect(PairingCheck.problem(host: "192.168.1.5") == nil)
    #expect(PairingCheck.problem(host: "100.101.1.2") == nil)
    #expect(PairingCheck.problem(host: "8.8.8.8") != nil)
    #expect(PairingCheck.problem(host: "evil.example.com") != nil)
}

@Test func fingerprintIsShortAndStable() {
    let key = Data((0..<32).map { UInt8($0) })
    #expect(PairingCheck.fingerprint(key) == PairingCheck.fingerprint(key))
    #expect(PairingCheck.fingerprint(key).count == 19)   // "XXXX-XXXX-XXXX-XXXX"
}

@Test func everyKindOfLineBreakAndWrappingCounts() {
    #expect(ApprovalText.needsExpansion("a\u{2028}b\u{2028}c\u{2028}d\u{2028}rm -rf ~"))   // line separators
    #expect(ApprovalText.visible("a\rb\rrm -rf ~") == "a␍b␍rm -rf ~")                    // carriage returns are shown, not hidden
    #expect(ApprovalText.needsExpansion("a\u{85}b\u{85}c\u{85}d\u{85}e"))                  // next-line
    #expect(ApprovalText.needsExpansion(String(repeating: "x ", count: 70)))              // 140 chars that wrap past 4 lines
    #expect(!ApprovalText.needsExpansion("git status"))
}

@Test func hostsWithTricksAreRefused() {
    for host in ["192.168.1.5%evil", "192.168.1.5@evil.com", "192.168.1.5/x", "192.168.1.5#x", "[fe80::1]", "fe80::1%en0/x", "192.168.1.5 "] {
        #expect(PairingCheck.problem(host: host) != nil, "\(host) should be refused")
    }
    #expect(PairingCheck.problem(host: "fe80::1%en0") == nil)
    #expect(!AddressFilter.isAllowed("10.0.0.1%x"))
}
