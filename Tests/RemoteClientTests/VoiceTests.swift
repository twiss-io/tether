@preconcurrency import AVFoundation
import Foundation
import Testing
@testable import RemoteClient

@Test func stopIsAWholeSentence() {
    for t in ["Stop.", "stop stop", "Okay, stop", "Cancel that", "Never mind.", "Tether, stop please"] { #expect(VoiceWords.isStop(t), "\(t)") }
    for t in ["Stop the music", "Cancel my lunch tomorrow", "Don't stop", "", "Open Stop Motion Studio"] { #expect(!VoiceWords.isStop(t), "\(t)") }
    #expect(VoiceWords.isGoodbye("That's all, please") && !VoiceWords.isGoodbye("say bye to Mei"))
}

@Test func sayingYesNeverApproves() {
    #expect(VoiceWords.isRefusal("No.") && VoiceWords.isRefusal("don’t") && VoiceWords.isRefusal("stop"))
    for t in ["Yes", "Go ahead", "Send it", "No problem, go ahead"] { #expect(!VoiceWords.isRefusal(t)) }
}

@Test func tethersOwnVoiceIsntTheirs() {
    let saying = "You have two meetings today. The first is at ten with Mei."
    #expect(VoiceWords.isEcho("you have two meetings", of: saying))
    #expect(VoiceWords.isEcho("the first is at then with Mei", of: saying))
    #expect(!VoiceWords.isEcho("actually move the first one", of: saying))
    #expect(!VoiceWords.isEcho("stop", of: saying))
    #expect(!VoiceWords.isEcho("open notes", of: ""))
}

@Test func unfinishedThoughts() {
    for t in ["Open Spotify and", "Send a message to", "Find the", "Remind me to um"] { #expect(VoiceWords.isUnfinished(t), "\(t)") }
    for t in ["Open Spotify", "Turn it on", "Log in", "What is this?", "Close that", "Play some jazz."] { #expect(!VoiceWords.isUnfinished(t), "\(t)") }
}

@Test func answersAreSaidPlainly() {
    #expect(VoiceWords.spoken("**Done.** See [the page](https://x.com/a/b) or https://www.apple.com/mac/very/long") == "Done. See the page or apple.com")
    #expect(VoiceWords.spoken("Like this:\n```\nprint(1)\n```\nOK.") == "Like this: The code is on your phone. OK.")
}

@Test func sentencesAreSaidAsTheyreFinished() {
    var f = SentenceFeeder()
    #expect(f.add("You have") == [])
    #expect(f.add("You have 3.5 hours free. The") == ["You have 3.5 hours free."])
    #expect(f.add("You have 3.5 hours free. The first is at ten.") == [])          // maybe "ten.30"
    #expect(f.finish("You have 3.5 hours free. The first is at ten.") == ["The first is at ten."])
    #expect(f.finish("You have 3.5 hours free. The first is at ten.") == [])
}

@Test func aNewMessageStartsAgain() {
    var f = SentenceFeeder()
    #expect(f.add("Let me check. ") == ["Let me check."])
    #expect(f.finish("All done.") == ["All done."])
    var whole = SentenceFeeder()
    #expect(whole.finish("Opened Notes.") == ["Opened Notes."])
}

private func run(_ d: inout TurnDetector, from: Double, for seconds: Double, level: Double) -> [(Double, TurnDetector.Action)] {
    stride(from: from, to: from + seconds, by: 0.05).compactMap { t in let a = d.hear(level: level, at: t); return a == .none ? nil : (t, a) }
}

@Test func aTurnEndsSoonAfterTheyStopSpeaking() {
    var d = TurnDetector()
    #expect(run(&d, from: 0, for: 3, level: -60).isEmpty)                          // nothing said: waits
    #expect(run(&d, from: 3, for: 1, level: -20).isEmpty)
    let first = run(&d, from: 4, for: 0.5, level: -60)
    #expect(first.map(\.1) == [.settle])
    d.understood("Open Notes")
    let end = run(&d, from: 4.5, for: 1, level: -60).first
    #expect(end?.1 == .end && end!.0 - 3.95 < 0.8)
}

@Test func aPauseMidThoughtIsWaitedFor() {
    var d = TurnDetector()
    _ = run(&d, from: 0, for: 1, level: -20)
    d.understood("Open Notes and")
    #expect(!run(&d, from: 1, for: 1.5, level: -60).contains { $0.1 == .end })
    _ = run(&d, from: 2.5, for: 0.5, level: -20)
    d.understood("Open Notes and Safari")
    #expect(run(&d, from: 3, for: 1, level: -60).contains { $0.1 == .end })
}

@Test func aFanDoesntCountAsTalking() {
    var d = TurnDetector()
    _ = run(&d, from: 0, for: 8, level: -42)                                       // noisy room from the start
    d.reset()
    _ = run(&d, from: 8, for: 1, level: -18)
    d.understood("Open Notes")
    #expect(run(&d, from: 9, for: 1.2, level: -42).contains { $0.1 == .end })
}

/// Speaks in memory and listens to it: no microphone, no speaker.
@Test(.timeLimit(.minutes(1))) func whatTetherSaysCanBeUnderstood() async throws {
    let us = Locale(identifier: "en_US")
    guard await Ears.isReady(us) else { print("Ears: not ready here, so not tested"); return }
    let ears = try #require(await Ears(us) { _ in }), mouth = Mouth()
    func play(_ t: String) async { for await b in mouth.say(t) { ears.hear(b) } ; let q = AVAudioPCMBuffer(pcmFormat: Mouth.format, frameCapacity: 12_000)!; q.frameLength = 12_000; ears.hear(q) }
    await play("What's on my calendar tomorrow?")
    #expect(VoiceWords.words(await ears.settle()) == ["what's", "on", "my", "calendar", "tomorrow"])
    ears.nextTurn()
    await play("Open Spotify and play some jazz.")
    #expect(VoiceWords.words(await ears.finish()) == ["open", "spotify", "and", "play", "some", "jazz"])
}

// MARK: Talking it through

private func card(_ id: UUID, partial: String = "", answer: String? = nil, question: PendingQuestion? = nil) -> RequestCard {
    var c = RequestCard(id: id, text: "x", backend: .mac); c.partial = partial; c.answer = answer; c.status = answer == nil ? nil : .done; c.question = question; return c
}

@Test func aRequestIsSentAndItsAnswerSpoken() {
    var f = TalkFlow(), id = UUID()
    #expect(f.heard("What's on today?") == [.send("What's on today?")])
    f.sent(id)
    #expect(f.update(card(id, partial: "You have two meetings. The")) == [.say("You have two meetings.")])
    #expect(f.update(card(id, partial: "You have two meetings. The first is at ten.", answer: "You have two meetings. The first is at ten.")) == [.say("The first is at ten.")])
    #expect(!f.isWorking)
}

@Test func stopStopsTheWorkAndTheTalking() {
    var f = TalkFlow(), id = UUID()
    _ = f.heard("Tidy my desktop"); f.sent(id)
    #expect(f.heard("Stop!") == [.hush, .cancel(id)])
    #expect(f.update(card(id, answer: "Cancelled")) == [.say("Cancelled")])
    #expect(f.heard("stop") == [.hush])
    #expect(f.heard("That's all") == [.hush, .say("You're welcome."), .end])
}

@Test func whatsSaidWhileItWorksIsDoneNext() {
    var f = TalkFlow(), a = UUID()
    _ = f.heard("Open Notes"); f.sent(a)
    #expect(f.heard("then play some jazz") == [.say("I'll do that next.")])
    #expect(f.update(card(a, answer: "Opened Notes.")) == [.say("Opened Notes."), .send("then play some jazz")])
}

@Test func questionsAreReadOutAndOnlyNoCanBeSaid() {
    var f = TalkFlow(), id = UUID()
    _ = f.heard("Delete lunch"); f.sent(id)
    let q = PendingQuestion(id: "q1", kind: .pick, text: "Delete Lunch?", detail: nil, options: ["Go ahead", "Don't"])
    #expect(f.update(card(id, question: q)) == [.say("Delete Lunch? Tap your phone to go ahead, or say no.")])
    #expect(f.update(card(id, question: q)) == [])                        // once
    #expect(f.heard("Yes, go ahead") == [.say("Tap your phone to go ahead.")])
    #expect(f.heard("No") == [.answer(id, "q1", "1"), .say("Okay, I won't.")])
    let other = PendingQuestion(id: "q2", kind: .pick, text: "Which one?", detail: nil, options: ["Mei", "Tom"])
    _ = f.update(card(id, question: other))
    #expect(f.heard("no") == [.say("Choose on your phone.")])
    let confirm = PendingQuestion(id: "q3", kind: .confirm, text: "Run this?", detail: "rm", options: [])
    _ = f.update(card(id, question: confirm))
    #expect(f.heard("don't") == [.answer(id, "q3", "n"), .say("Okay, I won't.")])
}

@Test func soundWithoutWordsIsntSent() {
    var f = TalkFlow()
    for t in [".", "…", " ? ", "-"] { #expect(f.heard(t).isEmpty, "\(t)") }
    #expect(f.heard("Open Notes.") == [.send("Open Notes.")])
    #expect(!VoiceWords.hasWords(".") && VoiceWords.hasWords("ok"))
}

@Test func sayingNoToAQuestionIsNeverMistakenForItsOwnVoice() {
    let asked = "Delete Lunch? Tap your phone to go ahead, or say no."
    for t in ["No.", "no", "Stop", "That's all", "don't"] { #expect(!VoiceWords.isOwnVoice(t, said: asked, secondsAgo: 0.6), "\(t)") }
    #expect(VoiceWords.isOwnVoice("tap your phone to go ahead", said: asked, secondsAgo: 0.6))
    #expect(!VoiceWords.isOwnVoice("tap your phone to go ahead", said: asked, secondsAgo: 5))    // long after: it's them
}

// MARK: At the Mac, the person answers out loud

@Test func atTheMacYesIsSaid() {
    var f = TalkFlow(voiceCanApprove: true), id = UUID()
    _ = f.heard("Delete lunch"); f.sent(id)
    let q = PendingQuestion(id: "q1", kind: .pick, text: "Delete Lunch?", detail: nil, options: ["Go ahead", "Don't"])
    #expect(f.update(card(id, question: q)) == [.say("Delete Lunch? Shall I?")])        // nothing in it that sounds like yes
    f.listening()
    #expect(f.heard("Yes please") == [.answer(id, "q1", "0"), .say("Okay.")])
    let pick = PendingQuestion(id: "q2", kind: .pick, text: "Which Mei?", detail: nil, options: ["Mei Tan", "Mei Lim"])
    #expect(f.update(card(id, question: pick)) == [.say("Which Mei? Mei Tan or Mei Lim?")])
    f.listening()
    #expect(f.heard("Mei Lim") == [.answer(id, "q2", "1"), .say("Okay.")])
    let confirm = PendingQuestion(id: "q3", kind: .confirm, text: "Run this?", detail: nil, options: [])
    _ = f.update(card(id, question: confirm))
    f.listening()
    #expect(f.heard("go ahead") == [.answer(id, "q3", "y"), .say("Okay.")])
}

@Test func withoutHandsFreeYesStillTakesATap() {
    var f = TalkFlow(), id = UUID()
    _ = f.heard("Delete lunch"); f.sent(id)
    _ = f.update(card(id, question: PendingQuestion(id: "q1", kind: .pick, text: "Delete Lunch?", detail: nil, options: ["Go ahead", "Don't"])))
    #expect(f.heard("yes") == [.say("Tap your phone to go ahead.")])
}

@Test func aWordOrTwoIsTreatedAsUnfinished() {
    for t in ["We", "To the", "La la", "Can you"] { #expect(VoiceWords.isUnfinished(t), "\(t)") }
    for t in ["Stop", "No", "Yes", "Open Notes", "Play", "Louder", "That's all", "Pause music"] { #expect(!VoiceWords.isUnfinished(t), "\(t)") }
}

@Test func yesOnlyAnswersAPlainGoAheadQuestion() {
    var f = TalkFlow(voiceCanApprove: true), id = UUID()
    _ = f.heard("Message Mei"); f.sent(id)
    let three = PendingQuestion(id: "q1", kind: .pick, text: "Send it how?", detail: nil, options: ["Send now", "Send later", "Don't"])
    #expect(f.update(card(id, question: three)) == [.say("Send it how? Send now, Send later or Don't?")])
    f.listening()
    #expect(f.heard("yes") == [.say("Say which one.")])                     // not the first option by default
    #expect(f.heard("send later") == [.answer(id, "q1", "1"), .say("Okay.")])
}

@Test func detailsNobodyHeardNeedAClick() {
    var f = TalkFlow(voiceCanApprove: true), id = UUID()
    _ = f.heard("Clean up"); f.sent(id)
    let q = PendingQuestion(id: "q1", kind: .confirm, text: "Run this?", detail: "rm -rf ~/Downloads/old", options: [])
    #expect(f.update(card(id, question: q)) == [.say("Run this? Check it in Tether's window and click Go ahead, or say no.")])
    f.listening()
    #expect(f.heard("yes") == [.say("Click Go ahead in Tether's window for this one, or say no.")])
    #expect(f.heard("no") == [.answer(id, "q1", "n"), .say("Okay, I won't.")])
}

@Test func aYesFromBeforeTheQuestionDoesntCount() {
    var f = TalkFlow(voiceCanApprove: true), id = UUID()
    _ = f.heard("Delete lunch"); f.sent(id)
    _ = f.update(card(id, question: PendingQuestion(id: "q1", kind: .pick, text: "Delete Lunch?", detail: nil, options: ["Go ahead", "Don't"])))
    #expect(f.heard("yes") == [.say("Delete Lunch? Shall I?")])               // not yet listening for the answer: ask again
    f.listening()
    #expect(f.heard("yes") == [.answer(id, "q1", "0"), .say("Okay.")])
}

@Test func talkingOverItIsYoursOnlyWhenItIsntItsOwnWords() {
    let saying = "You have two meetings today. The first is at ten with Mei."
    #expect(!VoiceWords.isTalkingOver("you have two meetings", saying: saying))           // its own voice
    #expect(!VoiceWords.isTalkingOver("ok", saying: saying))                               // one word could be anything
    #expect(VoiceWords.isTalkingOver("stop", saying: saying))
    #expect(VoiceWords.isTalkingOver("actually open Safari instead", saying: saying))
}

@Test func aQuestionCutShortIsAskedAgainBeforeYesCounts() {
    var f = TalkFlow(voiceCanApprove: true), id = UUID()
    _ = f.heard("Delete lunch"); f.sent(id)
    _ = f.update(card(id, question: PendingQuestion(id: "q1", kind: .pick, text: "Delete Lunch?", detail: nil, options: ["Go ahead", "Don't"])))
    f.listening(); f.interrupted()
    #expect(f.heard("yes") == [.say("Delete Lunch? Shall I?")])
    f.listening()
    #expect(f.heard("yes") == [.answer(id, "q1", "0"), .say("Okay.")])
}

@Test func aSpecificOptionMustBeSaidByName() {
    var f = TalkFlow(voiceCanApprove: true), id = UUID()
    _ = f.heard("Message Mei"); f.sent(id)
    let q = PendingQuestion(id: "q1", kind: .pick, text: "Send this to Mei?", detail: nil, options: ["Send it", "Don't"])
    #expect(f.update(card(id, question: q)) == [.say("Send this to Mei? Send it or Don't?")])
    f.listening()
    #expect(f.heard("yes") == [.say("Say which one.")])
    #expect(f.heard("send it") == [.answer(id, "q1", "0"), .say("Okay.")])
}

@Test func thankingItEndsTheConversation() {
    for t in ["Thank you", "Thanks!", "Thank you, Tether", "That's all for now", "You're done", "We're done", "That's it", "Goodbye", "OK thanks", "Cheers"] {
        #expect(VoiceWords.isGoodbye(t), "\(t)")
    }
    for t in ["Thanks, now open Safari", "Thank Mei for the cake", "Is it done?"] { #expect(!VoiceWords.isGoodbye(t), "\(t)") }
    var f = TalkFlow()
    #expect(f.heard("Thank you") == [.hush, .say("You're welcome."), .end])
}

// MARK: From real tries at the Mac

@Test func whatTheEngineLeavesTrailingIsUnfinished() {
    for t in ["Tonight...", "You save a whole...", "Could you see...?", "Open the…"] { #expect(VoiceWords.isUnfinished(t), "\(t)") }
    for t in ["I", "Show me"] { #expect(VoiceWords.isUnfinished(t), "\(t)") }
    #expect(!VoiceWords.isUnfinished("Show me my calendar"))
}

@Test func itsOwnSentenceIsTakenOutOfWhatTheySaid() {
    let said = "Could I see what? I can look at your screen if you'd like."
    #expect(VoiceWords.withoutOwnWords("Could you see? Could I see what?", said: said) == "Could you see?")
    #expect(VoiceWords.withoutOwnWords("Open Safari", said: said) == "Open Safari")
    #expect(VoiceWords.withoutOwnWords("I can look at your screen if you'd like", said: said) == "")
}

@Test func aFragmentWaitsLongForTheRest() {
    var d = TurnDetector()
    _ = run(&d, from: 0, for: 1, level: -20)
    d.understood("Tonight...")
    #expect(!run(&d, from: 1, for: 4, level: -60).contains { $0.1 == .end })        // thinking about it
}

@Test func aQuestionWaitingIsKnown() {
    var f = TalkFlow(voiceCanApprove: true), id = UUID()
    #expect(!f.awaitingAnswer)
    _ = f.heard("Delete lunch"); f.sent(id)
    _ = f.update(card(id, question: PendingQuestion(id: "q1", kind: .pick, text: "Delete Lunch?", detail: nil, options: ["Go ahead", "Don't"])))
    #expect(f.awaitingAnswer)
    // Its own words taken out of "Shall I? Yes" leave "Yes": that must not answer. The whole thing doesn't.
    f.listening()
    #expect(f.heard("Delete Lunch? Shall I? Yes") == [.say("Say yes or no.")])
}

@Test func everydayYesesCount() {
    for t in ["Yes, correct", "Yeah, do it", "OK go", "Sure, delete it", "Yes correct.", "Yep that's right"] { #expect(VoiceWords.isApproval(t), "\(t)") }
    for t in ["Yes but don't delete it", "Wait", "Yes, no, stop", "I'm not sure", "Yes I want you to send the whole thing to everyone right now",
              "Go right ahead and delete everything", "Right, open Safari"] { #expect(!VoiceWords.isApproval(t), "\(t)") }
    #expect(!VoiceWords.isPlainApproval("OK, send to everyone") && VoiceWords.isPlainApproval("Go ahead"))
}

@Test func endingOnSaysIsUnfinished() {
    for t in ["Make a note says", "Make a note saying", "Make a note called", "Send Mei a message that says"] { #expect(VoiceWords.isUnfinished(t), "\(t)") }
}

@Test func aMisheardHeyTetherIsJustTheGreeting() {
    #expect(VoiceWords.withoutGreeting("Hey data open Google Chrome") == "open Google Chrome")
    #expect(VoiceWords.withoutGreeting("Hi Tyler, can you hear me?") == "can you hear me?")
    #expect(VoiceWords.withoutGreeting("Data analysis for Q3") == "Data analysis for Q3")      // not a greeting
    var f = TalkFlow()
    #expect(f.heard("Hey Tada, open Spotify") == [.send("open Spotify")])
}

@Test func theEngineIsToldWhatWordsToExpect() {
    let w = VoiceWords.vocabulary(apps: ["Notes", "Telegram", "Visual Studio Code"])
    #expect(w.contains("Tether") && w.contains("YouTube") && w.contains("Telegram") && w.contains("Visual Studio Code"))
    #expect(Set(w).count == w.count)
}

@Test func aGreetingIsntTidiedAwayFromAnAnswer() {
    var f = TalkFlow(voiceCanApprove: true), id = UUID()
    _ = f.heard("Delete lunch"); f.sent(id)
    _ = f.update(card(id, question: PendingQuestion(id: "q1", kind: .pick, text: "Delete Lunch?", detail: nil, options: ["Go ahead", "Don't"])))
    f.listening()
    #expect(f.heard("OK Tyler, sure") == [.say("Say yes or no.")])
}

@Test func handsFreePhoneWaitsForPlaybackAndTakesOneReply() {
    var f = TalkFlow.handsFreePhone
    let id = UUID()
    f.sent(id)
    let q = PendingQuestion(id: "phone", kind: .pick, text: "Send to Mei?", detail: nil, options: ["Go ahead", "Don't"])
    let prompt = f.update(card(id, question: q))
    #expect(prompt == [.say("Send to Mei? Shall I?")])
    #expect(f.heard("yes") == prompt)
    f.listening()
    f.interrupted()
    #expect(f.heard("yes") == prompt)
    f.listening()
    #expect(f.heard("yes please") == [.answer(id, "phone", "0"), .say("Okay.")])
    #expect(f.update(card(id, question: q)).isEmpty)
    #expect(!f.awaitingAnswer)
}

@Test func handsFreePhoneCanDeclineOrChooseByName() {
    var f = TalkFlow.handsFreePhone
    let id = UUID()
    f.sent(id)
    _ = f.update(card(id, question: PendingQuestion(id: "1", kind: .confirm, text: "Continue?", detail: nil, options: [])))
    #expect(f.heard("no") == [.answer(id, "1", "n"), .say("Okay, I won't.")])
    _ = f.update(card(id, question: PendingQuestion(id: "2", kind: .pick, text: "Which calendar?", detail: nil, options: ["Work", "Home"])))
    f.listening()
    #expect(f.heard("work") == [.answer(id, "2", "0"), .say("Okay.")])
}

@Test func overlayShowsTheWholeAnswerOnce() {
    var f = TalkFlow.overlay
    let id = UUID()
    f.sent(id)
    #expect(f.update(card(id, partial: "First sentence. ")).isEmpty)
    #expect(f.update(card(id, answer: "First sentence. Second sentence.")) == [.say("First sentence. Second sentence.")])
    #expect(!f.isWorking)
}

@Test func overlayKeepsTheQuestionVisibleAndWaitsForFreshSpeech() {
    var f = TalkFlow.overlay
    let id = UUID()
    f.sent(id)
    let q = PendingQuestion(id: "q", kind: .pick, text: "Send to Jo?", detail: nil, options: ["Go ahead", "Don't"])
    let prompt = f.update(card(id, partial: "Checking. ", question: q))
    #expect(prompt == [.say("Send to Jo? Say yes or no.")])
    #expect(f.heard("yes") == prompt)
    f.listening()
    #expect(f.update(card(id, partial: "New text. ", question: q)).isEmpty)
    #expect(f.heard("yes") == [.answer(id, "q", "0"), .say("Okay.")])
}
