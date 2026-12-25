import Foundation
import RemoteCore

/// A spoken conversation with the Mac: what to do with each thing said, and what to say back. No sound in here, so it can be tested.
public struct TalkFlow: Sendable {
    public enum Effect: Equatable, Sendable {
        case send(String)
        case saveRule(String)
        case cancel(UUID)
        case answer(UUID, String, String)
        case say(String)
        /// Stop talking now.
        case hush
        /// The conversation is over.
        case end
    }

    private var current: UUID?
    private var waiting = false
    public private(set) var pending: [String] = []
    public var rules = VoiceRules("")
    private var proposed: String?
    private var previous: String?
    private var skip = false
    private var cancelling = false
    private var feeder = SentenceFeeder()
    private var asked: Set<String> = []
    private var question: (request: UUID, q: PendingQuestion)?
    /// The question has been read out in full and the microphone is open again: only now can a yes answer it.
    private var armed = false

    /// Hands-free sessions accept replies once the prompt has been presented.
    public static var handsFreePhone: Self { Self(voiceCanApprove: true) }

    public static var overlay: Self {
        var flow = Self(voiceCanApprove: true)
        flow.visual = true
        return flow
    }
    private var visual = false
    private let voiceCanApprove: Bool

    public init(voiceCanApprove: Bool = false) { self.voiceCanApprove = voiceCanApprove }

    public var isWorking: Bool { waiting || current != nil }
    /// A question is waiting for an answer.
    public var awaitingAnswer: Bool { question != nil || proposed != nil }

    /// Listening again, after anything it said.
    public mutating func listening() { if awaitingAnswer { armed = true } }
    /// Cut short while speaking: the question may not have been heard in full, so it's read again before a yes counts.
    public mutating func interrupted() { armed = false }

    /// A plain go-ahead-or-not question, with nothing left out of what was read aloud.
    private static func yesNo(_ q: PendingQuestion) -> Bool {
        // Only "Go ahead", "OK" and the like: a yes to "Send it" should be said as "send it".
        q.kind == .confirm ? q.options.isEmpty || q.options.allSatisfy { VoiceWords.isPlainApproval($0) || VoiceWords.isRefusal($0) }
            : q.options.count == 2 && q.options.contains(where: VoiceWords.isRefusal) && q.options.contains { VoiceWords.isPlainApproval($0) && !VoiceWords.isRefusal($0) }
    }
    private static func needsClick(_ q: PendingQuestion) -> Bool {
        !(q.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || VoiceWords.spoken(q.text) != q.text.trimmingCharacters(in: .whitespacesAndNewlines)
            || q.options.contains { VoiceWords.spoken($0) != $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    /// They finished saying something.
    public mutating func heard(_ said: String) -> [Effect] {
        let raw = said.trimmingCharacters(in: .whitespacesAndNewlines)
        // While a question waits, an answer is taken as said: tidying away a greeting could turn "OK Tyler, sure" into a yes.
        let t = !awaitingAnswer ? VoiceWords.withoutGreeting(raw) : raw
        guard VoiceWords.hasWords(t) else { return [] }
        if VoiceWords.isGoodbye(t) { pending.removeAll(); return [.hush, .say("You're welcome."), .end] }
        if VoiceWords.isStop(t) || VoiceWords.words(t) == ["stop", "everything"] {
            question = nil
            armed = false
            cancelling = isWorking
            proposed = nil
            skip = false
            pending.removeAll()
            guard let id = current else { return [.hush] }
            return [.hush, .cancel(id)]
        }
        if cancelling { return [.say("Waiting for the task to stop.")] }
        if let (id, q) = question {
            if ["show details", "show me the details", "repeat the question"].contains(VoiceWords.words(t).joined(separator: " ")) {
                armed = false
                let detail = [q.text, q.detail].compactMap { $0 }.map(ApprovalText.visible).joined(separator: "\n")
                return [.say(detail + "\n" + prompt(q))]
            }
            if voiceCanApprove, !VoiceWords.isRefusal(t) {
                guard armed else { return [.say("\(VoiceWords.spoken(q.text)) " + prompt(q))] }
                if Self.needsClick(q) { return [.say("Click Go ahead in Tether's window for this one, or say no.")] }
                if Self.yesNo(q) {
                    guard VoiceWords.isApproval(t) || q.options.contains(where: { !VoiceWords.isRefusal($0) && VoiceWords.words($0) == VoiceWords.words(t) }) else { return [.say("Say yes or no.")] }
                    question = nil; armed = false
                    return [.answer(id, q.id, q.kind == .confirm ? "y" : String(q.options.firstIndex { !VoiceWords.isRefusal($0) }!)), .say("Okay.")]
                }
                // Several choices: only by name.
                let matches = q.options.indices.filter { VoiceWords.words(q.options[$0]) == VoiceWords.words(t) }
                guard matches.count == 1, let i = matches.first else { return [.say("Say which one.")] }
                question = nil; armed = false
                return [.answer(id, q.id, String(i)), .say("Okay.")]
            }
            guard VoiceWords.isRefusal(t) else { return [.say("Tap your phone to go ahead.")] }
            if q.kind == .confirm { question = nil; armed = false; return [.answer(id, q.id, "n"), .say("Okay, I won't.")] }
            guard let no = q.options.firstIndex(where: { VoiceWords.isRefusal($0) || ["cancel", "not now", "leave it"].contains($0.lowercased()) }) else { return [.say("Choose on your phone.")] }
            question = nil; armed = false
            return [.answer(id, q.id, String(no)), .say("Okay, I won't.")]
        }
        if let proposed {
            if VoiceWords.isRefusal(t) {
                self.proposed = nil
                return [.say("Shortcut discarded.")]
            }
            guard armed, VoiceWords.words(t) == ["save", "shortcut"] else {
                return [.say(proposed + ". Say “save shortcut” or “no”.")]
            }
            self.proposed = nil
            armed = false
            rules.incorporate(proposed)
            return [.saveRule(proposed), .say("Shortcut saved.")]
        }
        if t.lowercased().hasPrefix("when i say ") {
            guard !isWorking else { return [.say("Wait until the queue is clear to teach a shortcut.")] }
            guard let rule = VoiceRules.learn(t) else { return [.say("Try “When I say work mode, open Notes”.")] }
            armed = false
            proposed = rule
            return [.say(rule + ". Say “save shortcut” or “no”.")]
        }

        switch VoiceWords.words(t).joined(separator: " ") {
        case "cancel the last task", "cancel last task":
            return [.say(pending.popLast() == nil ? "Nothing queued." : "Removed the last queued task.")]
        case "clear the queue", "clear queue":
            pending.removeAll()
            return [.say("Queue cleared.")]
        case "what's queued", "show queue", "what is queued":
            return [.say(pending.isEmpty ? "Nothing queued." : pending.joined(separator: " • "))]
        case "do the third one first", "do the second one first":
            let index = VoiceWords.words(t).contains("third") ? 2 : 1
            guard pending.indices.contains(index) else { return [.say("That task isn't queued.")] }
            let task = pending.remove(at: index)
            pending.insert(task, at: 0)
            return [.say("Up next — " + task)]
        case "skip that", "skip this task":
            guard isWorking else { return [.say("Nothing to skip.")] }
            cancelling = true
            skip = true
            guard let current else { return [.hush] }
            return [.hush, .cancel(current)]
        default: break
        }
        if let replacement = VoicePlan.replacement(t) {
            pending = [rules.resolve(replacement)]
            guard isWorking else { return [dispatchNext()] }
            cancelling = true
            skip = true
            guard let current else { return [.hush] }
            return [.hush, .cancel(current)]
        }
        let normal = VoiceWords.localCommand(t)
        if rules.resolve(t) == t, normal == t, VoiceWords.isUnfinished(t) { return [] }
        let correction = VoicePlan.correction(t, previous: pending.last ?? previous)
        if let correction, !pending.isEmpty {
            pending[pending.count - 1] = correction
            return [.say("Updated — " + correction)]
        }
        let resolved = rules.resolve(correction ?? t)
        let tasks = VoicePlan.commands(resolved == t ? rules.resolve(normal) : resolved)
        guard pending.count + tasks.count <= 20 else { return [.say("Queue full. Try again later.")] }
        pending.append(contentsOf: tasks)
        if isWorking { return [.say("I'll do that next.")] }
        return [dispatchNext()]
    }

    private mutating func dispatchNext() -> Effect {
        waiting = true
        let text = pending.removeFirst()
        previous = text
        return .send(text)
    }

    /// How to answer, out loud. At the Mac it never contains a yes word, so even an echo of it couldn't agree to anything.
    private func prompt(_ q: PendingQuestion) -> String {
        let yesNo = q.options.isEmpty || q.kind == .confirm || q.options.contains(where: VoiceWords.isRefusal)
        guard voiceCanApprove else { return yesNo ? "Tap your phone to go ahead, or say no." : "Choose on your phone." }
        if Self.needsClick(q) { return "Check it in Tether's window and click Go ahead, or say no." }
        return Self.yesNo(q) ? (visual ? "Say yes or no." : "Shall I?") : q.options.formatted(.list(type: .or).locale(Locale(identifier: "en_GB"))) + "?"
    }

    /// The request that was just sent.
    @discardableResult
    public mutating func sent(_ id: UUID) -> [Effect] {
        current = id; asked.removeAll(); waiting = false; feeder = SentenceFeeder()
        // The user may have said stop while the phone was awaiting the network write.
        return cancelling ? [.cancel(id)] : []
    }

    /// What the Mac has said so far about the current request.
    public mutating func update(_ c: RequestCard) -> [Effect] {
        guard c.id == current else { return [] }
        if cancelling && c.answer == nil { return [] }
        var out: [Effect] = []
        if let q = c.question {
            // Streaming updates can still contain a question we already answered.
            if asked.insert(q.id).inserted {
                armed = false
                question = (c.id, q)
                out.append(.say("\(VoiceWords.spoken(q.text)) " + prompt(q)))
            }
        } else if question?.request == c.id { question = nil }
        guard let answer = c.answer else { return visual ? out : out + feeder.add(c.partial).map(Effect.say) }
        out += visual ? [.say(answer)] : feeder.finish(answer).map(Effect.say)
        current = nil; question = nil
        if !pending.isEmpty {
            if c.status == .done || (skip && c.status == .cancelled) { out.append(dispatchNext()) }
            else { pending.removeAll(); out.append(.say("Remaining tasks cancelled.")) }
        }
        skip = false
        cancelling = false
        return out
    }
}
