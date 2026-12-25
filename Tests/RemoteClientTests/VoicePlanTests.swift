import Foundation
import Testing
@testable import RemoteClient
import RemoteCore

private func finished(_ id: UUID) -> RequestCard {
    var card = RequestCard(id: id, text: "request", backend: .mac)
    card.answer = "Done."
    card.status = .done
    return card
}

@Test func voiceQueuePreservesOrderAndCorrections() {
    var flow = TalkFlow.overlay
    let id = UUID(), second = UUID()
    _ = flow.heard("Open Safari")
    flow.sent(id)
    _ = flow.heard("Open Slack")
    _ = flow.heard("Open Mail")
    _ = flow.heard("No, I meant Notes")
    #expect(flow.pending == ["Open Slack", "Open Notes"])
    #expect(flow.update(finished(id)).last == .send("Open Slack"))
    flow.sent(second)
    #expect(flow.update(finished(second)).last == .send("Open Notes"))
}

@Test func voiceQueueCancelsAndProtectsDictation() {
    var flow = TalkFlow.handsFreePhone
    let id = UUID()
    #expect(flow.heard("Open Safari and then open Notes") == [.send("Open Safari")])
    flow.sent(id)
    #expect(flow.pending == ["open Notes"])
    _ = flow.heard("Stop everything")
    #expect(flow.update(finished(id)) == [.say("Done.")])
    let note = "Make a note saying open Safari and then open Notes"
    #expect(flow.heard(note) == [.send(note)])
}

@Test func voiceWakeRequiresExplicitName() {
    var wake = WakeGate(name: "Tether")
    #expect(wake.accept("hey data open Safari", at: 0) == nil)
    #expect(wake.accept("I said Hey Tether", at: 1) == nil)
    #expect(wake.accept("Hey Tether, open Files", at: 2) == "open Files")
    #expect(wake.accept("open Mail", at: 3) == nil)
    #expect(wake.accept("Hey Tether!", at: 4) == "")
    #expect(wake.accept("open Notes", at: 6) == "open Notes")
    #expect(wake.accept("open Mail", at: 7) == nil)
    _ = wake.accept("Hey Tether", at: 9)
    #expect(wake.accept("open Mail", at: 20) == nil)
}

@Test func voiceShortcutsAreExactAndNeverApprove() {
    let rules = VoiceRules("Twists = Twiss\nwork mode = Open Safari and then open Notes\nyes = open Mail")
    #expect(rules.resolve("WORK mode!") == "Open Safari and then open Notes")
    #expect(rules.resolve("Open Twists") == "Open Twiss")
    #expect(rules.resolve("Make a note saying Twists") == "Make a note saying Twists")
    #expect(rules.resolve("yes") == "yes")
    var flow = TalkFlow.overlay
    flow.rules = rules
    #expect(flow.heard("work mode") == [.send("Open Safari")])
    #expect(flow.pending == ["open Notes"])
}

@Test func detailedVoiceReviewCannotApproveHiddenCommands() {
    var f = TalkFlow.overlay
    let id = UUID()
    f.sent(id)
    var c = RequestCard(id: id, text: "example", backend: .mac)
    c.question = PendingQuestion(id: "a", kind: .confirm, text: "Run?", detail: "rm -rf temp", options: [])
    _ = f.update(c)
    f.listening()
    #expect(f.heard("show details").description.contains("rm -rf temp"))
    #expect(f.heard("yes").allSatisfy { if case .say = $0 { true } else { false } })
    #expect(f.awaitingAnswer)
}

@Test func voiceQueueDoesNotContinueAfterFailure() {
    var f = TalkFlow.overlay
    let id = UUID()
    _ = f.heard("Open Notes and then open Safari")
    f.sent(id)
    var c = finished(id)
    c.status = .failed
    #expect(!f.update(c).contains(.send("open Safari")))
    #expect(f.pending.isEmpty)
    #expect(!f.isWorking)
}

@Test func teachWithoutRunningOrOverwritingAnApproval() {
    var f = TalkFlow.overlay
    let effects = f.heard("When I say work mode, open Notes and then open Safari")
    #expect(f.awaitingAnswer)
    #expect(!effects.contains(.send("open Notes")))
    #expect(!f.heard("save shortcut").contains(.saveRule("work mode = open Notes and then open Safari")))
    f.listening()
    #expect(f.heard("save shortcut").contains(.saveRule("work mode = open Notes and then open Safari")))
    #expect(!f.awaitingAnswer)
    #expect(f.heard("work mode") == [.send("open Notes")])
    #expect(f.pending == ["open Safari"])
    #expect(VoiceRules.learn("When I say yes, open Safari") == nil)
}

@Test func shortContextCommandsAreComplete() {
    for phrase in ["Explain this", "Fix this", "Summarise this", "Describe this", "Morning briefing", "Undo that", "Hey Tether", "Clear queue", "Continue"] {
        #expect(!VoiceWords.isUnfinished(phrase))
    }
}
