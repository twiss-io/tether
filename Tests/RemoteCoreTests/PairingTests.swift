import Foundation
import Testing
@testable import RemoteCore

@Test func payloadURLRoundTrip() throws {
    let p = PairingPayload(macName: "Alex's MacBook Pro", host: "192.168.1.20", port: 47800,
                           macKey: Data((0..<32).map { UInt8($0) }), code: PairingCode.generate())
    #expect(p.url.scheme == "tether")
    #expect(PairingPayload(url: p.url) == p)
}

@Test func payloadRejectsWrongSchemeOrMissingField() throws {
    #expect(PairingPayload(url: URL(string: "https://pair?v=1&name=a&host=h&port=1&key=AA&code=c")!) == nil)
    #expect(PairingPayload(url: URL(string: "tether://pair?v=1&name=a&host=h&port=1&key=AA")!) == nil)
    #expect(PairingPayload(url: URL(string: "tether://pair?v=1&name=a&host=h&port=notanumber&key=AA&code=c")!) == nil)
}

@Test func codeIsSingleUse() {
    let now = Date()
    var w = PairingWindow(code: "abc", opened: now)
    do { let r = w.consume("abc", now: now); #expect(r) }
    do { let r = w.consume("abc", now: now); #expect(!r) }
}

@Test func codeExpiresAfter120s() {
    let now = Date()
    var a = PairingWindow(code: "abc", opened: now)
    do { let r = a.consume("abc", now: now.addingTimeInterval(121)); #expect(!r) }
    var b = PairingWindow(code: "abc", opened: now)
    do { let r = b.consume("abc", now: now.addingTimeInterval(119)); #expect(r) }
}

@Test func wrongCodeRejected() {
    var w = PairingWindow(code: "abc", opened: Date())
    do { let r = w.consume("abd", now: Date()); #expect(!r) }
    do { let r = w.consume("abc", now: Date()); #expect(r) }
}

@Test func generatedCodesAreLongAndDistinct() {
    let a = PairingCode.generate(), b = PairingCode.generate()
    #expect(a != b)
    #expect(a.count == 22)
}

@Test func addressFilter() {
    for ok in ["127.0.0.1", "192.168.1.20", "10.1.2.3", "172.20.0.5", "100.101.102.103", "169.254.3.4",
               "::1", "fe80::1%en0", "fd12::5"] {
        #expect(AddressFilter.isAllowed(ok), "\(ok) should be allowed")
    }
    for bad in ["8.8.8.8", "172.32.0.1", "100.128.0.1", "2001:4860::8888", "not-an-ip"] {
        #expect(!AddressFilter.isAllowed(bad), "\(bad) should be refused")
    }
}

@Test func wrongGuessesCannotBlockTheRealCode() {
    var w = PairingWindow(code: "right", opened: Date())
    for i in 0..<50 { let r = w.consume("wrong\(i)", now: Date()); #expect(!r) }
    let r = w.consume("right", now: Date())
    #expect(r)
}
