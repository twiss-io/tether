import Foundation
import Testing
import RemoteCore
import HelperCore
import RemoteClient

@MainActor @Test(.timeLimit(.minutes(1))) func fileExchangePairedRoundTrip() async throws {
    let backend = E2EBackend()
    let (server, payload) = try await makeHelper(backend)
    let identity = IdentityKey.generate()
    let store = ConversationStore()
    let client = ClientSession(identity: identity, macs: PairedMacStore(defaults: UserDefaults(suiteName: UUID().uuidString)!), store: store)
    try #require(try await client.pair(with: payload, deviceName: "Files"))
    try #require(await eventually { client.status != nil })
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
        SharedAccess.clear(identity.publicKeyData)
        try? fm.removeItem(at: root)
        client.disconnect()
    }
    var access = SharedAccess()
    try access.select(root)
    access.uploads = true
    access.save(identity.publicKeyData)
    let token = UUID()
    var result: ExchangeResult?
    client.onMessage = { message in
        if case .exchange(let id, let value) = message, id == token { result = value }
    }
    let bytes = Data(repeating: 123, count: Exchange.chunk)
    await client.send(.exchange(token, .upload(["file.txt"], offset: 0, total: bytes.count, data: bytes)))
    try #require(await eventually { result == .received(bytes.count) })
    await client.send(.exchange(token, .download(["file.txt"], offset: 0)))
    try #require(await eventually { result == .part(bytes, total: bytes.count) })
    SharedAccess.clear(identity.publicKeyData)
    await client.send(.exchange(token, .list([])))
    #expect(await eventually { if case .failure = result { true } else { false } })
    #expect(store.cards.isEmpty)
    #expect(backend.runs == 0)
    client.disconnect()
    await server.stop()
}
