import Foundation
import Testing
import RemoteCore
import HelperCore
import RemoteClient

@MainActor @Test(.timeLimit(.minutes(1))) func handoffRequiresCurrentPhoneAndOnlyImportsText() async throws {
    let backend = E2EBackend()
    let (server, payload) = try await makeHelper(backend)
    let store = ConversationStore()
    let client = ClientSession(identity: .generate(), macs: PairedMacStore(defaults: UserDefaults(suiteName: UUID().uuidString)!), store: store)
    try #require(try await client.pair(with: payload, deviceName: "Phone"))
    #expect(await eventually { client.status != nil })
    let target = try #require(await server.handoffTarget)
    let turns = [ChatExcerpt(question: "What is my next meeting?", answer: "Team meeting")]
    let before = store.currentChat
    #expect(await server.share(turns, with: target))
    #expect(await eventually { store.cards.count == 1 })
    #expect(store.currentChat == before)
    #expect(store.cards.first?.answer == "Team meeting")
    #expect(store.running.isEmpty)
    #expect(backend.runs == 0)
    await server.disconnectAll()
    #expect(await server.share(turns, with: target) == false)
    client.disconnect()
    await server.stop()
}
