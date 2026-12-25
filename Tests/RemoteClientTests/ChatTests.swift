import Foundation
import Testing
import RemoteCore
@testable import RemoteClient

@MainActor private func say(_ s: ConversationStore, _ text: String, _ answer: String) {
    let id = UUID()
    s.addPending(id: id, text: text, backend: .mac)
    s.apply(.answer(id: id, seq: 1, text: answer, status: .done))
}

@MainActor @Test func chatsKeepTheirOwnMessages() {
    let s = ConversationStore()
    say(s, "plan my trip", "Here's a plan"); say(s, "add sintra", "Added")
    let trip = s.currentChat
    s.newChat()
    #expect(s.messages.isEmpty)
    say(s, "play music", "Playing")
    #expect(s.messages.map(\.text) == ["play music"])
    #expect(s.chats.map(\.title) == ["play music", "plan my trip"])          // latest first, named after the first message
    #expect(s.chats.last?.preview == "Added")
    s.currentChat = trip
    #expect(s.messages.map(\.text) == ["plan my trip", "add sintra"])
    #expect(s.searchChats("SINTRA").map(\.id) == [trip])
}

@MainActor @Test func deletingTheOpenChatStartsAFreshOne() {
    let s = ConversationStore()
    say(s, "a", "b")
    let old = s.currentChat
    s.delete(chat: old)
    #expect(s.cards.isEmpty && s.currentChat != old)
}

@MainActor @Test func chatsSurviveARestartAndOldHistoryStillLoads() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("chats-\(UUID()).json")
    let s = ConversationStore()
    say(s, "one", "1"); s.newChat(); say(s, "two", "2")
    try s.save(to: url)
    let loaded = ConversationStore()
    try loaded.load(from: url)
    #expect(loaded.chats.count == 2 && loaded.messages.map(\.text) == ["two"])   // reopens the last chat
    // Saved before chats existed: no "chat" in the file.
    var old = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [[String: Any]]
    for i in old.indices { old[i]["chat"] = nil }
    try JSONSerialization.data(withJSONObject: old).write(to: url)
    let legacy = ConversationStore()
    try legacy.load(from: url)
    #expect(legacy.chats.count == 1 && legacy.messages.count == 2)
}
