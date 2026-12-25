import Foundation
import Testing
import RemoteCore
import HelperCore
import RemoteClient

@MainActor struct HistorySyncTests {
    @Test func backfillLiveAndReconnect() async throws {
        let backend = E2EBackend()
        let (server, payload) = try await makeHelper(backend)
        let source = ConversationStore(), phone = ConversationStore()
        let client = ClientSession(identity: .generate(), macs: PairedMacStore(defaults: UserDefaults(suiteName: UUID().uuidString)!), store: phone)
        let before = phone.currentChat
        func add(_ text: String) {
            let id = UUID()
            source.addPending(id: id, text: text, backend: .mac)
            source.apply(.answer(id: id, seq: 1, text: "OK", status: .done))
        }
        add("before")
        await server.setHistoryProvider { key, known in source.history(for: key, excluding: known) }
        try #require(try await client.pair(with: payload, deviceName: "Phone"))
        #expect(await eventually { phone.cards.count == 1 })
        add("live")
        await server.refreshHistory()
        #expect(await eventually { phone.cards.count == 2 })
        client.disconnect()
        add("offline")
        let mac = try #require(client.mac)
        #expect(client.connect(to: mac))
        #expect(await eventually { phone.cards.count == 3 })
        #expect(phone.cards.map(\.id) == source.cards.map(\.id))
        #expect(phone.chats.map(\.id) == [source.currentChat])
        #expect(phone.currentChat == before)
        #expect(backend.runs == 0)
        client.disconnect()
        await server.stop()
    }
}

extension HistorySyncTests {
    @Test(.timeLimit(.minutes(1))) func editsRequirePermissionAndSurviveReconnect() async throws {
        let (server, payload) = try await makeHelper(E2EBackend())
        let mac = ConversationStore(), phone = ConversationStore()
        let client = ClientSession(identity: .generate(), macs: PairedMacStore(defaults: UserDefaults(suiteName: UUID().uuidString)!), store: phone)
        let chat = mac.currentChat, id = UUID()
        mac.addPending(id: id, text: "Test", backend: .mac)
        mac.apply(.answer(id: id, seq: 1, text: "OK", status: .done))
        await server.setHistoryProvider { key, known in mac.history(for: key, excluding: known) }
        let received = AsyncStream<Bool>.makeStream()
        await server.setLibrary { _, edits in
            if !edits.isEmpty { received.continuation.yield(true) }
            return nil
        }
        try #require(try await client.pair(with: payload, deviceName: "Phone"))
        #expect(await eventually { client.historySyncEnabled == false })
        await client.send(.chatEdits([ChatChange(chat: chat, field: .trash, value: "1")]))
        var iterator = received.stream.makeAsyncIterator()
        #expect(await iterator.next() == true)
        received.continuation.finish()
        await server.setLibrary { key, updates in
            let shared = mac.shareableChats(for: key)
            mac.mergeChanges(updates.filter { shared.contains($0.chat) })
            return mac.changes
        }
        await server.refreshHistory()
        #expect(await eventually { client.historySyncEnabled == true })
        #expect(mac.trash.isEmpty)
        let pair = try #require(client.mac)
        client.disconnect()
        phone.edit(chat, .title, "Offline")
        mac.edit(chat, .pin, "1")
        #expect(client.connect(to: pair))
        #expect(await eventually { mac.chats.first?.title == "Offline" && phone.chats.first?.isPinned == true })
        mac.edit(chat, .trash, "1")
        await server.refreshHistory()
        #expect(await eventually { phone.trash.count == 1 })
        client.disconnect()
        await server.stop()
    }
}
