import Testing
import Foundation
import CryptoKit
@testable import RemoteCore

@Test func roomIdMatchesTheRelaysOwnSum() {
    // Same key, same answer as relay/src/index.ts roomId().
    #expect(RelayRoom.id(for: Data(0..<32)) == "Yw3NKWbEM2aRElRIu7JbTw")
}

@Test func theMacSignsTheExactTextTheRelayChecks() throws {
    #expect(RelayAuth.message(room: "R", nonce: "N") == Data("tether-relay-v1:R:N".utf8))
    let id = IdentityKey.generate()
    let sig = try RelayAuth.sign(room: "R", nonce: "N", identity: id)
    let pub = try Curve25519.Signing.PublicKey(rawRepresentation: id.publicKeyData)
    #expect(pub.isValidSignature(sig, for: Data("tether-relay-v1:R:N".utf8)))
}

@Test func onlySecureRelayAddressesAreAccepted() {
    #expect(RelayURL.check("wss://relay.example.com")?.absoluteString == "wss://relay.example.com")
    #expect(RelayURL.check("  wss://relay.example.com/  ")?.absoluteString == "wss://relay.example.com")
    #expect(RelayURL.check("https://relay.example.com")?.absoluteString == "wss://relay.example.com")
    #expect(RelayURL.check("relay.example.com")?.absoluteString == "wss://relay.example.com")
    #expect(RelayURL.check("ws://127.0.0.1:8787")?.absoluteString == "ws://127.0.0.1:8787")
    #expect(RelayURL.check("ws://localhost:8787")?.absoluteString == "ws://localhost:8787")
    #expect(RelayURL.check("ws://relay.example.com") == nil)       // plain text over the internet
    #expect(RelayURL.check("http://relay.example.com") == nil)
    #expect(RelayURL.check("wss://user:pw@relay.example.com") == nil)
    #expect(RelayURL.check("wss://relay.example.com/x?y=1") == nil)
    #expect(RelayURL.check("ftp://x") == nil)
    #expect(RelayURL.check("") == nil)
}

@Test func relayEndpointsCarryTheRoom() {
    let base = URL(string: "wss://relay.example.com")!
    #expect(RelayURL.phone(base, room: "R").absoluteString == "wss://relay.example.com/v1/phone?room=R")
    #expect(RelayURL.mac(base, room: "R", token: nil).absoluteString == "wss://relay.example.com/v1/mac?room=R")
    #expect(RelayURL.mac(base, room: "R", token: "a b&c").absoluteString == "wss://relay.example.com/v1/mac?room=R&token=a%20b%26c")
    #expect(RelayURL.accept(base, room: "R", session: "S").absoluteString == "wss://relay.example.com/v1/accept?room=R&session=S")
}

/// Otherwise a link could name a harmless home address and still send the phone out to a stranger's Mac.
@Test func aPairingLinkCantNameARelay() {
    let ok = PairingPayload(macName: "Mac", host: "192.168.1.2", port: 47800, macKey: Data(repeating: 7, count: 32), code: "c")
    let sneaky = URL(string: ok.url.absoluteString + "&relay=wss%3A%2F%2Fevil.example.com")!
    #expect(PairingPayload(url: sneaky) == ok)
}

@Test func olderPhonesAndMacsIgnoreTheRelayInStatus() throws {
    let s = HelperStatus(macName: "Mac", macReady: true, availableBackends: [], folders: [], busyRequestId: nil, displays: [],
                         viewing: false, controlling: false, relay: "wss://relay.example.com")
    let back = try WireCodec.decode(HelperStatus.self, from: WireCodec.encode(s))
    #expect(back.relay == "wss://relay.example.com")
    // A status from a Mac that predates relays still decodes.
    var json = try JSONSerialization.jsonObject(with: WireCodec.encode(s)) as! [String: Any]
    json.removeValue(forKey: "relay")
    let old = try WireCodec.decode(HelperStatus.self, from: JSONSerialization.data(withJSONObject: json))
    #expect(old.relay == nil)
}
