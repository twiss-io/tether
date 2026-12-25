import Foundation

/// What spoken words mean for the conversation itself, before anything is sent to the Mac.
public enum VoiceWords {
    static let stops: Set<String> = ["停止", "停下", "取消", "算了", "全部停止", "stop", "stop it", "stop that", "stop now", "cancel", "cancel that", "cancel it", "abort", "never mind", "nevermind", "forget it"]
    static let goodbyes: Set<String> = ["谢谢", "謝謝", "停止聆听", "停止聆聽", "再见", "再見", "goodbye", "bye", "bye bye", "stop listening", "that's all", "thats all", "that's all for now", "thats all for now", "that's it", "thats it",
                                        "i'm done", "im done", "we're done", "were done", "you're done", "youre done", "all done", "thank you", "thanks", "thank you so much",
                                        "thanks a lot", "cheers", "ok thanks", "okay thanks", "ok thank you", "okay thank you", "thank you that's all", "thanks that's all", "see you"]
    static let approvals: Set<String> = ["yes", "yeah", "yep", "yup", "sure", "ok", "okay", "go ahead", "do it", "yes please", "yes go ahead", "go for it", "confirm", "please do", "continue", "allow"]
    /// The words a request usually starts with: one or two of them can be a whole request ("play", "open notes").
    static let starts: Set<String> = ["explain", "summarise", "summarize", "translate", "fix", "describe", "morning", "evening", "clear", "continue", "save", "private", "open", "close", "quit", "play", "pause", "resume", "stop", "mute", "unmute", "skip", "next", "previous", "back", "scroll", "louder", "quieter",
                                      "go", "search", "show", "find", "reload", "refresh", "zoom", "undo", "new", "turn", "set", "start", "take", "send", "read", "what", "what's", "whats",
                                      "who", "where", "when", "how", "why", "launch", "tidy", "check", "volume", "maximize", "minimise", "minimize", "hide", "log", "sign"]
    static let refusals: Set<String> = ["不要", "不行", "不可以", "不", "no", "don't", "dont", "no don't", "no dont", "don't do it", "dont do it"]

    public static func words(_ t: String) -> [String] {
        t.lowercased().replacingOccurrences(of: "’", with: "'").components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'")).inverted).filter { !$0.isEmpty }
    }
    private static func said(_ t: String) -> String {
        var w = words(t)
        let polite: Set<String> = ["hey", "ok", "okay", "please", "tether"]
        while let f = w.first, polite.contains(f) { w.removeFirst() }
        while let l = w.last, polite.contains(l) { w.removeLast() }
        if w.count > 1, Set(w).count == 1 { w = [w[0]] }          // "stop, stop"
        return w.joined(separator: " ")
    }

    /// How "Tether" tends to come out of speech recognition.
    public static let tetherSoundsLike = "tether|data|tada|tyler|teddy|heather|feather|tatha|tetra"
    static let greeting = "^(?:hey|hi|hello|ok|okay)[ ,]+(?:\(tetherSoundsLike))\\b[ ,.!]*"

    /// "Hey Tether, open Spotify" (or "Hey data…") without the greeting.
    public static func withoutGreeting(_ t: String) -> String {
        let s = t.trimmingCharacters(in: .whitespacesAndNewlines)
        let r = s.replacingOccurrences(of: greeting, with: "", options: [.regularExpression, .caseInsensitive])
        return r.isEmpty ? s : r
    }

    /// Words the speech engine is told to expect: Tether, the apps on this Mac and everyday sites.
    public static func vocabulary(apps: [String] = []) -> [String] {
        var out: [String] = [], seen = Set<String>()
        for w in ["Tether", "YouTube", "Spotify", "Gmail", "Google", "Google Chrome", "Chrome", "Safari", "Notes", "Discord", "Telegram", "WhatsApp",
                  "Slack", "Calendar", "Finder", "Messages", "Mail", "Notion", "Figma", "Zoom", "Netflix", "Instagram", "Facebook", "LinkedIn", "ChatGPT", "Claude"] + apps
        where seen.insert(w.lowercased()).inserted { out.append(w) }
        return Array(out.prefix(200))
    }

    /// Any real word in it: speech recognition can return just "." for a cough or a noise.
    public static func hasWords(_ t: String) -> Bool { !words(t).isEmpty }

    /// The whole of what was said is a stop word. "Stop the music" is a request.
    public static func isStop(_ t: String) -> Bool { stops.contains(said(t)) }
    public static func isGoodbye(_ t: String) -> Bool { goodbyes.contains(said(t)) }
    /// A refusal is valid even before the approval prompt has finished playing.
    public static func isRefusal(_ t: String) -> Bool { refusals.contains(said(t)) || isStop(t) }
    /// "Yes", "yes, correct", "yeah, do it", "ok go": short, starting with a yes, and made only of yes words.
    /// Anything else in it ("…and delete everything") and it isn't a yes: they're asked again.
    public static func isApproval(_ t: String) -> Bool {
        if approvals.contains(said(t)) { return true }
        // "OK" counts here, so only "hey", "please" and "Tether" are set aside.
        var w = words(t)
        while let f = w.first, ["hey", "please", "tether"].contains(f) { w.removeFirst() }
        while let l = w.last, ["please", "tether"].contains(l) { w.removeLast() }
        let first: Set<String> = ["yes", "yeah", "yep", "yup", "sure", "ok", "okay", "correct", "affirmative", "absolutely"]
        let allowed = first.union(["right", "go", "ahead", "do", "it", "please", "that's", "thats", "that", "is", "fine", "exactly", "confirm", "delete", "send", "sounds", "good"])
        guard let head = w.first, first.contains(head), w.count <= 5, w.allSatisfy(allowed.contains) else { return false }
        return !isRefusal(t)
    }

    /// A button that only means go ahead ("Go ahead", "OK", "Yes"): nothing more specific.
    public static func isPlainApproval(_ label: String) -> Bool { approvals.contains(said(label)) }

    /// The microphone picked up Tether's own voice: nearly all of it is in what Tether is saying, in the same order.
    public static func isEcho(_ heard: String, of speaking: String) -> Bool {
        let h = words(heard), s = words(speaking)
        guard !h.isEmpty else { return true }
        guard !s.isEmpty else { return false }
        var i = 0, found = 0
        for w in h { if let at = s[i...].firstIndex(of: w) { found += 1; i = at + 1; if i >= s.count { break } } }
        return Double(found) / Double(h.count) >= 0.7
    }

    /// Heard just after Tether spoke and made of its words: its own voice, still in the room.
    /// Never stop, no or that's all: those are always theirs, even when Tether had just said them.
    public static func isOwnVoice(_ heard: String, said: String, secondsAgo: Double) -> Bool {
        guard !said.isEmpty, secondsAgo < 3, !isRefusal(heard), !isGoodbye(heard) else { return false }
        return isEcho(heard, of: said)
    }

    /// Heard while Tether is speaking: the person talking over it (stop, or several words it isn't saying). Only ever used to make it stop talking.
    public static func isTalkingOver(_ heard: String, saying: String) -> Bool {
        isStop(heard) || isRefusal(heard) || (words(heard).count >= 2 && !isEcho(heard, of: saying))
    }

    /// What they said, with any run of three or more of Tether's own recent words taken out: its voice, picked up with theirs.
    public static func withoutOwnWords(_ heard: String, said: String) -> String {
        let tokens = heard.split(whereSeparator: \.isWhitespace).map(String.init)
        let norm = tokens.map { words($0).joined(separator: " ") }
        let own = words(said)
        guard own.count >= 3 else { return heard }
        func isOwn(_ run: ArraySlice<String>) -> Bool {
            let r = Array(run)
            return own.count >= r.count && (0...(own.count - r.count)).contains { Array(own[$0..<$0 + r.count]) == r }
        }
        var keep = Array(repeating: true, count: tokens.count), i = 0
        while i < tokens.count {
            var j = i
            while j < tokens.count, !norm[j].isEmpty, isOwn(norm[i...j]) { j += 1 }
            if j - i >= 3 { for k in i..<j { keep[k] = false }; i = j } else { i += 1 }
        }
        return zip(tokens, keep).filter(\.1).map(\.0).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Normalize only standalone launch commands for known app names. Keep
    /// dictated content, questions, and all approval responses unchanged.
    public static func localCommand(_ text: String) -> String {
        let p = #"(?i)^(?:(?:请|請)?(?:帮我|幫我)?(?:打开|打開)\s*|(?:can (?:you )?(?:help me )?)?open\s+)([\p{L} ]+?)(?:[,， ]*(?:lah|leh|can|可以吗|可以嗎))?[.?!。？！]*$"#
        guard text.count <= 80,
              let m = try? NSRegularExpression(pattern: p).firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range(at: 1), in: text) else { return text }
        // Plain English commands should retain their original spelling and punctuation.
        let target = text[r].trimmingCharacters(in: .whitespaces)
        let translated = ["日历": "Calendar", "日曆": "Calendar", "备忘录": "Notes", "備忘錄": "Notes",
                          "谷歌浏览器": "Google Chrome", "谷歌瀏覽器": "Google Chrome", "提醒事项": "Reminders",
                          "提醒事項": "Reminders", "计算器": "Calculator", "計算機": "Calculator", "访达": "Finder"]
        if let app = translated[target] { return "Open " + app }
        guard !text.lowercased().hasPrefix("open ") || text[r.upperBound...].contains(where: \.isLetter),
              let app = vocabulary().first(where: { $0.caseInsensitiveCompare(target) == .orderedSame }) else { return text }
        return "Open " + app
    }

    /// Cut off mid-thought: more is coming.
    public static func isUnfinished(_ t: String) -> Bool {
        let open: Set<String> = ["says", "saying", "named", "and", "or", "but", "the", "a", "an", "to", "in", "on", "of", "for", "with", "my", "then", "so", "um", "uh", "from", "at", "called", "that", "is", "into", "this"]
        // "Turn it on", "log in": these end sentences too, after something they belong to.
        let w = words(t)
        if w == ["hey", "tether"] { return false }
        if t.range(of: #"\p{Han}"#, options: .regularExpression) != nil {
            return ["打开", "打開", "帮我", "幫我", "然后", "然後", "还有", "還有", "请", "請"].contains(where: t.hasSuffix)
        }
        // The speech engine itself marks words that trail off.
        if t.range(of: #"(\.\.\.|…)[?!.]?\s*$"#, options: .regularExpression) != nil, !isGoodbye(t) { return true }
        // "Show me", "Can you": waiting for what.
        if (2...3).contains(w.count), ["me", "you"].contains(w.last!), !isGoodbye(t) { return true }
        // A word or two that isn't a request on its own ("We", "To the", "Can you"): they paused, more is coming.
        if (1...2).contains(w.count), !isStop(t), !isRefusal(t), !isApproval(t), !isGoodbye(t), !starts.contains(w[0]) { return true }
        guard let last = w.last, open.contains(last) else { return false }
        if ["on", "in"].contains(last), w.count >= 2, ["it", "that", "them", "log", "sign", "turn"].contains(w[w.count - 2]) { return false }
        if last == "that" || last == "this", w.count >= 2, !["and", "so", "said"].contains(w[w.count - 2]) { return false }
        return true
    }

    /// An answer as it should be said: no Markdown, code or web addresses.
    public static func spoken(_ answer: String) -> String {
        AnswerFormatter.blocks(answer).compactMap { b -> String? in
            guard case .text(let t) = b else { return "The code is on your phone." }
            var s = t.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            s = s.replacingOccurrences(of: #"https?://(?:www\.)?([^/\s]+)\S*"#, with: "$1", options: .regularExpression)
            s = s.replacingOccurrences(of: #"(?m)^\s*(?:#{1,6}|[-*•]|\d+\.)\s+"#, with: "", options: .regularExpression)
            return s.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
        }.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Hands out an answer a sentence at a time while it's still being written, so talking starts before it's finished.
public struct SentenceFeeder: Sendable {
    private var text = "", given = 0
    public init() {}

    /// The sentences that are complete and haven't been given yet.
    public mutating func add(_ written: String) -> [String] {
        take(written)
        let chars = Array(text)
        var out: [String] = [], start = given, i = given
        var code = chars[..<min(given, chars.count)].split(separator: "\n", omittingEmptySubsequences: false).filter { $0.starts(with: "```") }.count % 2 == 1
        while i < chars.count {
            if chars[i] == "`", i + 2 < chars.count, chars[i + 1] == "`", chars[i + 2] == "`", i == 0 || chars[i - 1] == "\n" { code.toggle(); i += 3; continue }
            // Ends a sentence only with a space after it: "3.5", "x.com" and a full stop still being written don't.
            if !code, i + 1 < chars.count, chars[i] == "\n" || ".!?".contains(chars[i]) && chars[i + 1].isWhitespace, i - start >= 2 {
                out.append(String(chars[start...i])); start = i + 1
            }
            i += 1
        }
        given = start
        return out.map(VoiceWords.spoken).filter { !$0.isEmpty }
    }

    /// Whatever is left of the finished answer.
    public mutating func finish(_ answer: String) -> [String] {
        var out = add(answer)
        let rest = VoiceWords.spoken(String(text.dropFirst(given)))
        given = text.count
        if !rest.isEmpty { out.append(rest) }
        return out
    }

    private mutating func take(_ written: String) {
        if !written.hasPrefix(String(text.prefix(given))) { given = 0 }         // another message began
        text = written
    }
}

/// Decides when someone has finished speaking, from how loud it is and what's been understood so far.
public struct TurnDetector: Sendable {
    public enum Action: Equatable, Sendable { case none
        /// Quiet: find out exactly what was said so far.
        case settle
        case end }

    /// Mid-thought, people pause for a good few seconds.
    static let settleAfter = 0.45, endAfter = 0.7, endUnfinished = 5.0
    static let memory = 3.0
    /// The quietest it has been lately: gaps between words reach down to the room's own noise, and a fan has no gaps.
    private var recent: [(at: Double, level: Double)] = []
    private var lastVoice: Double?, now = 0.0, began: Double?
    private var heard = "", settled = false, complete = false

    public init() {}

    /// `level` in dBFS. Call for every bit of sound.
    public mutating func hear(level: Double, at t: Double) -> Action {
        now = t
        if began == nil { began = t }
        recent.removeAll { t - $0.at > Self.memory }
        // Too early to know the room: they may have started talking at once.
        let floor = t - began! < Self.memory ? -60 : recent.lazy.map(\.level).min() ?? -60
        recent.append((t, level))
        if level > max(-48, floor + 12) { lastVoice = t; settled = false }
        guard let last = lastVoice, !heard.isEmpty || !settled else { return .none }
        let quiet = t - last
        if !settled, quiet >= Self.settleAfter { settled = true; return .settle }
        return !heard.isEmpty && quiet >= (!complete && VoiceWords.isUnfinished(heard) ? Self.endUnfinished : Self.endAfter) ? .end : .none
    }

    public mutating func understood(_ text: String, complete: Bool = false) {
        self.complete = complete
        heard = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !heard.isEmpty, lastVoice == nil { lastVoice = now }          // too soft to stand out, but they were words
    }
    /// After a turn. What the room sounds like is kept.
    public mutating func reset() { heard = ""; lastVoice = nil; settled = false }
}
