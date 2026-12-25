import Foundation
import Testing
@testable import HelperCore

/// Keeps the password in memory: tests never touch the Keychain.
private final class FakeSecret: SecretStoring, @unchecked Sendable { var value: String? }

@Suite struct RelayStoreTests {
    private func make() -> (RelayStore, FakeSecret) {
        let s = FakeSecret()
        return (RelayStore(defaults: UserDefaults(suiteName: "relaystore-\(UUID())")!, secret: s), s)
    }

    @Test func offUntilSetAndOffAgain() {
        let (store, secret) = make()
        #expect(store.url == nil)
        #expect(store.save(address: "relay.example.com", password: "pw"))
        #expect(store.url?.absoluteString == "wss://relay.example.com")
        #expect(store.password == "pw")
        store.turnOff()
        #expect(store.url == nil && secret.value == nil)
    }

    @Test func anUnsafeAddressChangesNothing() {
        let (store, _) = make()
        #expect(store.save(address: "relay.example.com", password: "pw"))
        #expect(!store.save(address: "http://relay.example.com", password: "other"))
        #expect(store.url?.absoluteString == "wss://relay.example.com" && store.password == "pw")
    }

    @Test func aPasswordIsKeptForItsOwnRelayOnly() {
        let (store, _) = make()
        #expect(store.save(address: "relay.example.com", password: "pw"))
        #expect(store.save(address: "wss://relay.example.com/", password: ""))     // left blank: unchanged
        #expect(store.password == "pw")
        #expect(store.save(address: "other.example.com", password: ""))            // never sent somewhere new
        #expect(store.password == nil)
    }
}
