import Foundation
import Testing
import RemoteCore
@testable import RemoteClient

@MainActor struct ChatLibraryTests {
    func add(_ store: ConversationStore, _ chat: UUID, _ owner: Data? = nil, _ text: String = "First") {
        let id = UUID()
        store.addPending(id: id, text: text, backend: .mac, chat: chat, from: owner == nil ? nil : "Phone", phoneOwner: owner)
        store.apply(.answer(id: id, seq: 1, text: "Answer", status: .done))
    }

    @Test func offlineEditsMergeByFieldAndTrashRestores() throws {
        let a = ConversationStore(), b = ConversationStore(), chat = a.currentChat
        add(a, chat)
        b.mergeHistory(a.history(for: Data(), excluding: []), from: "Mac")
        a.edit(chat, .title, "Project launch")
        b.edit(chat, .pin, "1")
        let older = a.changes
        a.mergeChanges(b.changes)
        b.mergeChanges(a.changes)
        #expect(b.searchChats("launch").first?.isPinned == true)
        b.edit(chat, .archive, "1")
        b.edit(chat, .trash, "1")
        a.mergeChanges(b.changes)
        #expect(a.chats.isEmpty && a.trash.count == 1 && a.currentChat != chat)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("history.json")
        try a.save(to: path)
        let loaded = ConversationStore()
        try loaded.load(from: path)
        #expect(loaded.trash.count == 1 && loaded.messages.isEmpty)
        loaded.edit(chat, .trash, "0")
        loaded.edit(chat, .title, "Updated")
        loaded.mergeChanges(older)
        #expect(loaded.chats.first?.title == "Updated")
        #expect(loaded.chats.first?.isArchived == true)
    }

    @Test func handoffOnlyUsesApprovedParticipantsAndCompletedTurns() {
        let a = ConversationStore(), chat = a.currentChat
        let mine = Data([1]), other = Data([2])
        add(a, chat, other, "private")
        add(a, chat)
        #expect(a.handoff(chat, for: mine, allowed: []) == nil)
        let text = a.handoff(chat, for: mine, allowed: [mine])
        #expect(text?.contains("First") == true && text?.contains("private") == false)
        add(a, chat, mine, "follow up")
        #expect(a.handoff(chat, for: nil, allowed: [mine])?.contains("follow up") == true)
        #expect(a.handoff(chat, for: nil, allowed: []) == nil)
        #expect(!a.shareableChats(for: mine).contains(chat))
    }
}
