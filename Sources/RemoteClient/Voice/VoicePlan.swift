import Foundation

/// An opt-in gate on local speech recognition. Only a separate, exact wake phrase
/// opens the next turn. A command in the same breath consumes it immediately.
public struct WakeGate: Sendable {
    public let name: String
    private var until: TimeInterval?
    public static let followUpSeconds: TimeInterval = 10
    public let followUp: Bool

    public init(name: String, followUp: Bool = false) {
        self.followUp = followUp
        let parts = VoiceWords.words(name)
        self.name = parts.isEmpty || parts.count > 3 ? "Tether" : name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Only a successfully completed request can renew an optional follow-up.
    public mutating func finished(at now: TimeInterval) {
        until = followUp ? now + Self.followUpSeconds : nil
    }

    public mutating func closeWindow() { until = nil }

    public func wakeCommand(_ text: String) -> String? {
        let separator = #"[\s,，:：.!?。！？]"#
        let prefix = #"(?i)^(?:hey"# + separator + "+|嘿" + separator + "*)" +
            NSRegularExpression.escapedPattern(for: name) + "(?=$|" + separator + ")" + separator + "*"
        guard let range = text.range(of: prefix, options: .regularExpression) else { return nil }
        return String(text[range.upperBound...])
    }

    public mutating func accept(_ raw: String, at now: TimeInterval) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let tail = wakeCommand(text) {
            until = tail.isEmpty ? now + 7 : nil
            return tail
        }
        guard let deadline = until, now < deadline, VoiceWords.hasWords(text) else { return nil }
        until = nil
        return text
    }
}

enum VoicePlan {
    /// Split only explicit chains of independent everyday controls. Dictation,
    /// searches, conditions and arbitrary agent instructions stay intact.
    static func commands(_ text: String) -> [String] {
        let pieces = text.replacingOccurrences(of: #"(?i),?\s+and then\s+"#, with: "\n", options: .regularExpression)
            .components(separatedBy: "\n")
        guard !text.contains("\n"), pieces.count > 1, pieces.allSatisfy({
            $0.range(of: #"(?i)^(?:open|launch|play|pause|mute|unmute|set volume to|scroll) [\p{L}\d %.-]{1,55}[.!]?$"#, options: .regularExpression) != nil
        }) else { return [text] }
        return pieces
    }

    /// A deliberate replacement, distinct from queueing an unrelated task.
    static func replacement(_ text: String) -> String? {
        let pattern = #"(?i)^(?:(?:stop|cancel) (?:that|this|it)[, ]+(?:and )?|actually[, ]+)((?:open|launch|play|scroll|set volume to) [\p{L}\d %.-]{1,55}) instead[.!]?$"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let match = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    static func correction(_ text: String, previous: String?) -> String? {
        guard let previous,
              let intro = text.range(of: #"(?i)^(?:no[, ]+)?(?:i meant|make that|actually make that)\s+"#, options: .regularExpression)
        else { return nil }
        let target = String(text[intro.upperBound...])
        guard VoiceWords.hasWords(target) else { return nil }
        if let action = previous.range(of: #"(?i)^(open|launch|play|search for|set volume to)\s+"#, options: .regularExpression),
           !target.lowercased().hasPrefix(previous[action].lowercased()) {
            return previous[action] + target
        }
        return nil
    }
}

/// Local, user-authored phrases. Do not transform dictation, confirmations or
/// content returned by a model. Expansion happens once, before queueing.
public struct VoiceRules: Sendable {
    public static let key = "voiceRules"
    private var replacements: [String: String] = [:]
    public var vocabulary: [String] { replacements.values.filter { $0.count <= 40 }.sorted() }
    public init(_ lines: String) {
        for line in lines.split(whereSeparator: \.isNewline).prefix(100) {
            let pair = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard pair.count == 2, !pair[0].isEmpty, !pair[1].isEmpty, pair[1].count <= 500,
                  !VoiceWords.isApproval(pair[0]), !VoiceWords.isRefusal(pair[0]) else { continue }
            replacements[VoiceWords.words(pair[0]).joined(separator: " ")] = pair[1]
        }
    }

    public func resolve(_ text: String) -> String {
        let words = VoiceWords.words(text)
        if let exact = replacements[words.joined(separator: " ")] { return exact }
        if let verb = words.first, ["open", "launch", "find"].contains(verb),
           let name = replacements[words.dropFirst().joined(separator: " ")], name.count <= 40 {
            return String(text.prefix(verb.count)) + " " + name
        }
        return text
    }
}

extension VoiceRules {
    /// Explicit spoken teaching is restricted to simple controls. Arbitrary
    /// user-authored agent instructions can still be entered in Settings.
    static func learn(_ text: String) -> String? {
        let pattern = #"(?i)^when i say\s+([\p{L}\d ']{1,36}?)[, ]+(open|launch|play|set volume to|scroll)\s+([\p{L}\d ,%.'-]{1,110})$"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let name = Range(m.range(at: 1), in: text),
              let verb = Range(m.range(at: 2), in: text) else { return nil }
        let phrase = String(text[name]).trimmingCharacters(in: .whitespaces)
        guard VoiceWords.hasWords(phrase), !VoiceWords.isApproval(phrase), !VoiceWords.isRefusal(phrase),
              !VoiceWords.isGoodbye(phrase), !["save shortcut", "go private", "private mode"].contains(phrase.lowercased()) else { return nil }
        return phrase + " = " + text[verb.lowerBound...].trimmingCharacters(in: .punctuationCharacters)
    }

    public static func save(_ rule: String, defaults: UserDefaults = .standard) -> VoiceRules {
        let old = defaults.string(forKey: key) ?? ""
        let name = VoiceWords.words(String(rule.prefix(while: { $0 != "=" })))
        let others = old.split(whereSeparator: \.isNewline).map(String.init).filter {
            VoiceWords.words(String($0.prefix(while: { $0 != "=" }))) != name
        }
        let saved = ([rule] + others).joined(separator: "\n")
        defaults.set(saved, forKey: key)
        return VoiceRules(saved)
    }

    mutating func incorporate(_ rule: String) {
        replacements.merge(Self(rule).replacements) { _, new in new }
    }
}

/// Keep enough trailing silence to finish the current phrase. Avoid feeding
/// long stretches of near-digital silence through the speech analyzer.
/// The microphone remains open and any perceptible sound resumes it immediately.
public struct StandbyAudio: Sendable {
    private var quietSeconds = 0.0
    public init() {}

    public mutating func shouldProcess(level: Double, duration: Double) -> Bool {
        if level > -65 { quietSeconds = 0 }
        else { quietSeconds += duration }
        return quietSeconds <= 1.5
    }
}
