import Foundation
import Testing
import RemoteCore
@testable import RemoteClient

private func tempURL() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("history-\(UUID()).json") }

@MainActor @Test func historySavesAndLoads() throws {
    let url = tempURL()
    let s = ConversationStore()
    for i in 0..<130 {
        let id = UUID()
        s.addPending(id: id, text: "request \(i)", backend: .mac)
        s.apply(.answer(id: id, seq: 1, text: "answer \(i)", status: .done))
        s.apply(.screenshot(id: id, seq: 2, jpeg: Data([UInt8(i % 255)])))
    }
    try s.save(to: url)
    let loaded = ConversationStore()
    try loaded.load(from: url)
    #expect(loaded.cards.count == ConversationStore.defaultHistoryLimit)                 // oldest dropped
    #expect(loaded.cards.last?.text == "request 129")
    #expect(loaded.cards.filter { $0.screenshot != nil }.count == ConversationStore.screenshotLimit)
    #expect(loaded.cards.last?.screenshot == Data([129]))
}

@MainActor @Test func aRunningRequestSurvivesAnAppRestart() throws {
    let url = tempURL()
    let s = ConversationStore()
    let id = UUID()
    s.addPending(id: id, text: "slow thing", backend: .claudeCode, folder: "/p")
    s.apply(.step(id: id, seq: 1, text: "Reading"))
    try s.save(to: url)
    let loaded = ConversationStore()
    try loaded.load(from: url)
    #expect(loaded.activeRequestId == id)              // so the session resumes it after relaunch
    #expect(loaded.lastSeq(for: id) == 1)
}

@MainActor @Test func historySearchLooksAtRequestsAndAnswers() {
    let s = ConversationStore()
    for (q, a) in [("open spotify", "Spotify is playing"), ("find tokyo notes", "Found 3 notes"), ("fix the build", "Tests pass now")] {
        let id = UUID()
        s.addPending(id: id, text: q, backend: .mac)
        s.apply(.answer(id: id, seq: 1, text: a, status: .done))
    }
    #expect(s.search("TOKYO").map(\.text) == ["find tokyo notes"])
    #expect(s.search("playing").map(\.text) == ["open spotify"])
    #expect(s.search("").count == 3)
    #expect(s.search("").first?.text == "fix the build")   // newest first
    #expect(s.search("nothing like this").isEmpty)
}

@MainActor @Test func forgettingEverythingClearsRunningRequestsToo() {
    let s = ConversationStore()
    let id = UUID()
    s.addPending(id: id, text: "running", backend: .mac)
    s.clearAll()
    #expect(s.cards.isEmpty)
}
