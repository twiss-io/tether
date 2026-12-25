import Foundation
import Testing
@testable import RemoteClient
import RemoteCore

struct VoiceUpgradeTests {
    @Test func followUpsAreOptInAndExpire() {
        var wake = WakeGate(name: "Tether")
        wake.finished(at: 10)
        #expect(wake.accept("Open Safari", at: 11) == nil)
        var follow = WakeGate(name: "Tether", followUp: true)
        #expect(follow.accept("Hey Tether, open Notes", at: 1) == "open Notes")
        #expect(follow.accept("Open Mail", at: 2) == nil)
        follow.finished(at: 4)
        #expect(follow.accept("Move it left", at: 8) == "Move it left")
        #expect(follow.accept("Move it right", at: 9) == nil)
        follow.finished(at: 11)
        #expect(follow.accept("Open Calendar", at: 21) == nil)
    }

    @Test func wakeRequiresWholeNameAndSupportsPunctuation() {
        var wake = WakeGate(name: "Tether")
        for background in ["Hey tetherball", "Did you say Hey Tether", "hey data", "HeY TEThered"] {
            #expect(wake.accept(background, at: 0) == nil)
        }
        #expect(wake.accept("Hey, Tether: open Notes", at: 2) == "open Notes")
        #expect(wake.accept("嘿，Tether，打开日历", at: 4) == "打开日历")
        #expect(wake.accept("Hey Tether", at: 5) == "")
        #expect(wake.accept("…", at: 6) == nil)
        #expect(wake.accept("Open Notes", at: 7) == "Open Notes")
    }

    @Test func interruptionWaitsForCancellationAndClearsOldQueue() {
        var f = TalkFlow.overlay
        let id = UUID()
        _ = f.heard("Open Notes and then open Slack")
        f.sent(id)
        #expect(f.heard("Stop that, open Safari instead.") == [.hush, .cancel(id)])
        #expect(f.pending == ["open Safari"])
        var card = RequestCard(id: id, text: "Open Notes", backend: .mac)
        card.answer = "Stopped."
        card.status = .cancelled
        #expect(f.update(card).last == .send("open Safari"))
        #expect(f.update(card).isEmpty)
    }

    @Test func replacementIsNotAnApprovalAndMustBeExplicit() {
        var f = TalkFlow.overlay
        let id = UUID()
        _ = f.heard("Open Notes")
        f.sent(id)
        var card = RequestCard(id: id, text: "Open Notes", backend: .mac)
        card.question = PendingQuestion(id: "question", kind: .confirm, text: "Allow?", detail: nil, options: [])
        _ = f.update(card)
        f.listening()
        for phrase in ["Stop that, open Safari instead", "Can lah", "可以啦", "帮我打开日历"] {
            #expect(f.heard(phrase).allSatisfy { if case .say = $0 { true } else { false } })
            #expect(f.awaitingAnswer)
        }
        #expect(f.heard("不要") == [.answer(id,"question","n"), .say("Okay, I won't.")])
        var note = TalkFlow.overlay
        let dictation = "Make a note saying stop that and open Safari instead"
        #expect(note.heard(dictation) == [.send(dictation)])
    }

    @Test func stopCancelsInFlightSendAndDisarmsOutstandingQuestions() {
        var f = TalkFlow.overlay
        let id = UUID()
        _ = f.heard("Open Safari")
        _ = f.heard("Stop")
        #expect(f.sent(id) == [.cancel(id)])
        var card = RequestCard(id: id, text: "Open Safari", backend: .mac)
        card.question = PendingQuestion(id: "question", kind: .confirm, text: "Allow?", detail: nil, options: [])
        #expect(f.update(card).isEmpty)
        #expect(!f.awaitingAnswer)
        #expect(!f.heard("yes").contains(.answer(id, "question", "y")))
    }

    @Test func shortMandarinAndSinglishCommandsLeaveDictationIntact() {
        for (raw, expected) in [("帮我打开日历。","Open Calendar"), ("打開備忘錄", "Open Notes"),
                                 ("Can help me open Chrome lah?", "Open Chrome"), ("Open Notes leh", "Open Notes"),
                                 ("Open Safari can?", "Open Safari"), ("Open Chrome 可以吗", "Open Chrome")] {
            var f = TalkFlow.overlay
            #expect(f.heard(raw) == [.send(expected)])
        }
        for raw in ["请帮我记录，打开日历", "Write down open Chrome lah", "Can help me open Notes and delete it?", "Open notes saying lah"] {
            #expect(VoiceWords.localCommand(raw) == raw)
        }
        #expect(!VoiceWords.isUnfinished("这是什么？"))
        #expect(VoiceWords.isUnfinished("帮我打开"))
        #expect(VoiceWords.isStop("停止！"))
        #expect(!VoiceWords.isStop("停止音乐"))
        #expect(VoiceWords.isGoodbye("停止聆聽"))
    }
}

extension VoiceUpgradeTests {
    @Test func standbySkipsOnlySustainedNearSilence() {
        var standby = StandbyAudio()
        #expect(standby.shouldProcess(level: -90, duration: 0.4) == true)
        #expect(standby.shouldProcess(level: -80, duration: 0.6) == true)
        #expect(!standby.shouldProcess(level: -80, duration: 1) == true)
        #expect(standby.shouldProcess(level: -56, duration: 0.02) == true)
        #expect(standby.shouldProcess(level: -80, duration: 0.5) == true)
        #expect(standby.shouldProcess(level: -40, duration: 0.05) == true)
    }
}
