import Foundation
import Testing
import RemoteCore
@testable import RemoteClient

@MainActor @Test func storeAppliesStepsAnswerScreenshot() {
    let s = ConversationStore()
    let id = UUID()
    s.addPending(id: id, text: "open spotify", backend: .mac)
    #expect(s.activeRequestId == id)
    s.apply(.step(id: id, seq: 1, text: "Opening"))
    s.apply(.partial(id: id, seq: 2, text: "Open"))
    s.apply(.answer(id: id, seq: 3, text: "Done", status: .done))
    s.apply(.screenshot(id: id, seq: 4, jpeg: Data([1])))
    let c = s.cards[0]
    #expect(c.steps == ["Opening"])
    #expect(c.answer == "Done" && c.status == .done)
    #expect(c.screenshot == Data([1]))
    #expect(c.lastSeq == 4)
    #expect(s.activeRequestId == nil)
}

@MainActor @Test func storeIgnoresDuplicateSeq() {
    let s = ConversationStore()
    let id = UUID()
    s.addPending(id: id, text: "x", backend: .mac)
    s.apply(.step(id: id, seq: 1, text: "a"))
    s.apply(.step(id: id, seq: 2, text: "b"))
    s.apply(.step(id: id, seq: 2, text: "b"))
    s.apply(.step(id: id, seq: 1, text: "a"))
    #expect(s.cards[0].steps == ["a", "b"])
    #expect(s.lastSeq(for: id) == 2)
}

@MainActor @Test func storeShowsAndClosesQuestion() {
    let s = ConversationStore()
    let id = UUID()
    s.addPending(id: id, text: "x", backend: .claudeCode)
    s.apply(.question(id: id, seq: 1, questionId: "q", kind: .confirm, text: "Allow Bash?", detail: "rm -rf build", options: []))
    #expect(s.cards[0].question == PendingQuestion(id: "q", kind: .confirm, text: "Allow Bash?", detail: "rm -rf build", options: []))
    s.apply(.questionClosed(id: id, seq: 2, questionId: "q", outcome: "No answer in time"))
    #expect(s.cards[0].question == nil)
    #expect(s.cards[0].closedNote == "No answer in time")
}

@MainActor @Test func storeKeepsMultilineAnswer() {
    let s = ConversationStore()
    let id = UUID()
    s.addPending(id: id, text: "x", backend: .mac)
    let text = "line1\nline2 ✅\n```\ncode\n```"
    s.apply(.answer(id: id, seq: 1, text: text, status: .done))
    #expect(s.cards[0].answer == text)
}

@MainActor @Test func messagesForUnknownRequestsAreIgnored() {
    let s = ConversationStore()
    s.apply(.step(id: UUID(), seq: 1, text: "stray"))
    #expect(s.cards.isEmpty)
}

@Test func connectionLabels() {
    #expect(ConnectionState.connected.label == "Connected")
    #expect(ConnectionState.unreachable.label == "Mac not reachable")
    #expect(ConnectionState.needsSetup.label == "Needs setup on Mac")
}

@Test func pairedMacsPersist() {
    let defaults = UserDefaults(suiteName: "test-\(UUID().uuidString)")!
    let store = PairedMacStore(defaults: defaults)
    let mac = PairedMac(id: Data([1, 2]), name: "Mac", host: "192.168.1.5", port: 47800)
    store.save(mac)
    #expect(PairedMacStore(defaults: defaults).macs == [mac])
    store.save(PairedMac(id: Data([1, 2]), name: "Mac", host: "192.168.1.9", port: 47800))
    #expect(PairedMacStore(defaults: defaults).macs.map(\.host) == ["192.168.1.9"])
    store.remove(mac)
    #expect(PairedMacStore(defaults: defaults).macs.isEmpty)
}

@Test func problemsAreShownInWords() {
    #expect(ConnectionState.needsSetup.label == "Needs setup on Mac")
    let st = HelperStatus(macName: "M", macReady: false, availableBackends: [],
                          folders: [], busyRequestId: nil, displays: [], viewing: false, controlling: false,
                          problem: "Claude Code isn't installed on your Mac.")
    #expect(st.problem?.contains("Claude Code") == true)
}

@MainActor @Test func closedNotesStayOnFinishedCards() {
    let s = ConversationStore()
    let id = UUID()
    s.addPending(id: id, text: "x", backend: .mac)
    s.apply(.question(id: id, seq: 1, questionId: "q", kind: .confirm, text: "Allow?", detail: nil, options: []))
    s.apply(.questionClosed(id: id, seq: 2, questionId: "q", outcome: "No answer in time"))
    s.apply(.answer(id: id, seq: 3, text: "The user said no.", status: .cancelled))
    #expect(s.cards[0].closedNote == "No answer in time")
}
