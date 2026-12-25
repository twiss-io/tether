import Foundation

/// Something Tether can do at once, without an AI.
public enum InstantCommand: Equatable, Sendable {
    public enum Slot: String, Sendable { case left, right, full }
    public enum Media: String, Sendable { case play, pause, next, previous }
    public enum Volume: Equatable, Sendable { case set(Int), up, down, mute, unmute }
    public enum Days: String, Sendable { case today, tomorrow, thisWeek, nextWeek }

    case undo
    case openApp(String)
    case openSite(name: String, url: URL)
    case media(Media)
    case volume(Volume)
    case arrange([Placement])
    case calendar(Days)
    case calculate(String)
    /// A shortcut in the app in front, like "cmd+r".
    case press(String)
    case scroll(down: Bool, pages: Double)
    /// A new note in Notes, made directly rather than by clicking.
    case note(String)
    /// A web search, shown in a browser (nil: the usual one).
    case search(String, app: String?)

    public struct Placement: Equatable, Sendable {
        public var app: String, slot: Slot
        public init(_ app: String, _ slot: Slot) { self.app = app; self.slot = slot }
    }
}

/// Recognises instant commands. The whole sentence has to fit: anything else (nil) goes to Claude,
/// so a wrong guess costs a few seconds instead of doing the wrong thing.
public struct InstantParser: Sendable {
    /// Names of the apps on this Mac.
    let apps: [String]
    /// The app in front, which decides what a shortcut would do.
    let front: String?
    public init(apps: [String], front: String? = nil) { self.apps = apps; self.front = front }

    static let sites: [String: String] = [
        "youtube": "https://www.youtube.com", "gmail": "https://mail.google.com", "google": "https://www.google.com",
        "google calendar": "https://calendar.google.com", "google drive": "https://drive.google.com", "google docs": "https://docs.google.com",
        "google sheets": "https://sheets.google.com", "google maps": "https://maps.google.com", "github": "https://github.com",
        "netflix": "https://www.netflix.com", "twitter": "https://x.com", "x": "https://x.com", "reddit": "https://www.reddit.com",
        "chatgpt": "https://chatgpt.com", "claude ai": "https://claude.ai", "linkedin": "https://www.linkedin.com",
        "instagram": "https://www.instagram.com", "facebook": "https://www.facebook.com", "amazon": "https://www.amazon.com",
        "wikipedia": "https://www.wikipedia.org", "tiktok": "https://www.tiktok.com", "twitch": "https://www.twitch.tv",
    ]
    static let nicknames = ["chrome": "Google Chrome", "vs code": "Visual Studio Code", "vscode": "Visual Studio Code", "word": "Microsoft Word",
                            "excel": "Microsoft Excel", "powerpoint": "Microsoft PowerPoint", "outlook": "Microsoft Outlook", "teams": "Microsoft Teams",
                            "zoom": "zoom.us", "settings": "System Settings", "apple music": "Music", "imessage": "Messages"]

    public func parse(_ text: String) -> InstantCommand? {
        let t = Self.plain(text)
        guard !t.isEmpty, t.count < 120 else { return nil }
        if ["undo", "undo that", "undo the last action", "undo last action", "undo that change"].contains(t) { return .undo }
        let kept = Self.trimmed(text)          // the words as said, for what's written or searched
        if let n = note(kept) { return n }
        if let s = search(kept) { return s }
        return calculate(t) ?? media(t) ?? volume(t) ?? calendar(t) ?? arrange(t) ?? scroll(t) ?? shortcut(t) ?? open(t)
    }

    /// Lower case, without politeness or punctuation at the ends.
    static func plain(_ text: String) -> String { trimmed(text).lowercased() }

    /// Without politeness or punctuation at the ends, in the case it was said.
    static func trimmed(_ text: String) -> String {
        var t = text.replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: CharacterSet(charactersIn: " .!?,\n"))
        // "Hey Tether", however it was heard ("Hey data", "Hi Tyler").
        t = t.replacingOccurrences(of: #"^(?:hey|hi|hello|ok|okay)[ ,]+(?:tether|data|tada|tyler|teddy|heather|feather|tatha|tetra)\b[ ,.!]*"#, with: "", options: [.regularExpression, .caseInsensitive])
        let lead = #"^(?:(?:hey|hi|ok|okay|please|tether|can you|could you|would you|will you|help me to|help me|i want you to|i want to|i'd like to|just|now)[ ,]+)+"#
        t = t.replacingOccurrences(of: lead, with: "", options: [.regularExpression, .caseInsensitive])
        t = t.replacingOccurrences(of: #"(?:[ ,]+(?:please|for me|now|thanks|thank you|right now))+$"#, with: "", options: [.regularExpression, .caseInsensitive])
        return t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }

    /// Groups of a whole-text match, ignoring case.
    static func matchAnyCase(_ pattern: String, _ t: String) -> [String]? {
        guard let r = try? NSRegularExpression(pattern: "^(?:" + pattern + ")$", options: .caseInsensitive),
              let m = r.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) else { return nil }
        return (1..<max(1, m.numberOfRanges)).map { Range(m.range(at: $0), in: t).map { String(t[$0]) } ?? "" }
    }

    /// The groups of a match of the whole text, or nil.
    static func match(_ pattern: String, _ t: String) -> [String]? {
        guard let r = try? NSRegularExpression(pattern: "^(?:" + pattern + ")$"),
              let m = r.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) else { return nil }
        return (1..<max(1, m.numberOfRanges)).map { Range(m.range(at: $0), in: t).map { String(t[$0]) } ?? "" }
    }

    // MARK: Kinds

    private func media(_ t: String) -> InstantCommand? {
        let music = "(?:the |my )?(?:music|song|track|spotify|playback)"
        if Self.match("(?:play|resume|unpause)(?: \(music))?", t) != nil { return .media(.play) }
        if Self.match("pause(?: \(music)| it)?|stop \(music)", t) != nil { return .media(.pause) }
        if Self.match("(?:(?:play |go to )?(?:the )?next|skip)(?: (?:the |this )?(?:song|track))?", t) != nil { return .media(.next) }
        if Self.match("(?:(?:play |go to )?(?:the )?(?:previous|last)|go back a) (?:song|track)", t) != nil { return .media(.previous) }
        return nil
    }

    /// Only in a browser: elsewhere the same keys reply to an email, run a program or indent code. (The idea and phrases come from Freefall.)
    private func shortcut(_ t: String) -> InstantCommand? {
        guard let front, ActionGuard.browsers.contains(front) else { return nil }
        for (phrase, keys) in [("(?:(?:go|switch) to )?(?:the )?next tab", "ctrl+tab"), ("(?:(?:go|switch) to )?(?:the )?(?:previous|last) tab", "ctrl+shift+tab"),
                               ("(?:go )?back(?: a page)?", "cmd+["), ("go forward(?: a page)?", "cmd+]"), ("(?:reload|refresh)(?: (?:the|this) page| it)?", "cmd+r"),
                               ("(?:open )?(?:a )?new tab", "cmd+t"), ("zoom in", "cmd+="), ("zoom out", "cmd+-")] where Self.match(phrase, t) != nil { return .press(keys) }
        return nil
    }

    private func scroll(_ t: String) -> InstantCommand? {
        guard let front, ActionGuard.app(front) == .allow else { return nil }
        if let g = Self.match("page (up|down)", t) { return .scroll(down: g[0] == "down", pages: 1) }
        if let g = Self.match("(?:scroll|go) (up|down) (?:by )?(half a|a|one|two|three|four|five) (?:page|screen)s?", t) {
            return .scroll(down: g[0] == "down", pages: ["half a": 0.5, "a": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5][g[1]]!)
        }
        if let g = Self.match("scroll (up|down)(?: (a (?:little |tiny )?bit|a little|more|a lot))?", t) {
            return .scroll(down: g[0] == "down", pages: g[1] == "a lot" ? 2 : g[1].isEmpty || g[1] == "more" ? 0.6 : 0.25)
        }
        return nil
    }

    private func note(_ t: String) -> InstantCommand? {
        let verb = "(?:make|create|add|write|start|take|jot down)(?: me)? "
        guard let g = Self.matchAnyCase("(?:open (?:the )?notes(?: app)?,? and )?(?:\(verb))?(?:a |an )?(?:new )?note(?: in notes)?(?:,|:| that says| saying| which says| with| reading) (.+)", t) else { return nil }
        let body = g[0].trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”"))
        return body.isEmpty ? nil : .note(body)
    }

    private func search(_ t: String) -> InstantCommand? {
        let browser = "(safari|chrome|google chrome|firefox|arc|brave|edge)"
        var query = "", name: String?
        if let g = Self.matchAnyCase("(?:in|on|using) \(browser),? (?:search|google|look up)(?: the web| google| online)?(?: for)? (.+)", t) { name = g[0]; query = g[1] }
        else if let g = Self.matchAnyCase("(?:search|look up)(?: in)?(?: \(browser)| the web| google| online)? for (.+?)(?: (?:in|on|using) \(browser))?", t) { name = g[0].isEmpty ? g[2] : g[0]; query = g[1] }
        else if let g = Self.matchAnyCase("google (.+?)(?: (?:in|on|using) \(browser))?", t) { name = g[1]; query = g[0] }
        query = query.trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”"))
        // "my email", "my files": not the web.
        guard !query.isEmpty, !query.lowercased().hasPrefix("my ") else { return nil }
        return .search(query, app: name.flatMap { $0.isEmpty ? nil : app($0) })
    }

    private func volume(_ t: String) -> InstantCommand? {
        if let g = Self.match("(?:set |turn |change )?(?:the |my )?volume (?:up to |down to |to |at )?(\\d{1,3}) ?(?:%|percent)?", t), let n = Int(g[0]), n <= 100 { return .volume(.set(n)) }
        if Self.match("(?:turn |set )?(?:the |my )?volume up|turn (?:it|the volume|the music|the sound) up|turn up (?:the )?(?:volume|music|sound)|louder", t) != nil { return .volume(.up) }
        if Self.match("(?:turn |set )?(?:the |my )?volume down|turn (?:it|the volume|the music|the sound) down|turn down (?:the )?(?:volume|music|sound)|quieter", t) != nil { return .volume(.down) }
        let what = "(?: (?:it|the (?:volume|sound|mac)|my mac))?"
        if Self.match("mute" + what, t) != nil { return .volume(.mute) }
        if Self.match("unmute" + what, t) != nil { return .volume(.unmute) }
        return nil
    }

    private func calendar(_ t: String) -> InstantCommand? {
        let when = "(today|tomorrow|this week|next week)"
        let patterns = ["what(?:'s| is|s) (?:on |in )?my (?:calendar|schedule)(?: like| looking like)? (?:for )?\(when)",
                        "(?:do i have |are there |have i got )?(?:any |anything )?(?:meetings?|events?|appointments?|on my calendar)(?: do i have)? (?:for )?\(when)",
                        "what (?:meetings|events|appointments)(?: do i have| are there)? (?:for )?\(when)",
                        "(?:show me |check )?my (?:calendar|schedule) (?:for )?\(when)"]
        for p in patterns {
            if let g = Self.match(p, t) { return .calendar(["today": .today, "tomorrow": .tomorrow, "this week": .thisWeek, "next week": .nextWeek][g[0]]!) }
        }
        return nil
    }

    private func calculate(_ t: String) -> InstantCommand? {
        guard let g = Self.match("(?:what(?:'s| is|s) |calculate |how much is )?([-0-9. +*x×/÷()]+|[-0-9. a-z]+)", t), !g[0].isEmpty else { return nil }
        var e = " " + g[0] + " "
        for (word, op) in [("divided by", "/"), ("multiplied by", "*"), ("times", "*"), ("plus", "+"), ("minus", "-"), ("×", "*"), ("÷", "/"), (" x ", "*")] {
            e = e.replacingOccurrences(of: word, with: op)
        }
        e = e.replacingOccurrences(of: " ", with: "")
        // Number, operator, number…: nothing else ever reaches the calculator.
        guard e.range(of: #"^-?\d+(?:\.\d+)?(?:[-+*/]-?\d+(?:\.\d+)?)+$"#, options: .regularExpression) != nil, e.count < 40 else { return nil }
        return .calculate(e)
    }

    private func arrange(_ t: String) -> InstantCommand? {
        let verb = "(?:put|move|place|snap|arrange|split|open|set)"
        let to = "(?:on |to |at )?(?:the |my )?(left|right)(?: side| half)?"
        if let g = Self.match("\(verb) (.+?) \(to)(?: and|,|, and) (.+?) \(to)", t), g[1] != g[3], let a = app(g[0]), let b = app(g[2]), a != b {
            return .arrange([.init(a, .init(rawValue: g[1])!), .init(b, .init(rawValue: g[3])!)])
        }
        for p in ["(?:\(verb) )?(.+?) and (.+?) (?:side by side|next to each other)", "split (?:the |my )?(?:screen (?:between|with) )?(.+?) and (.+?)"] {
            if let g = Self.match(p, t), let a = app(g[0]), let b = app(g[1]), a != b { return .arrange([.init(a, .left), .init(b, .right)]) }
        }
        if let g = Self.match("\(verb) (.+?) \(to)", t), let a = app(g[0]) { return .arrange([.init(a, .init(rawValue: g[1])!)]) }
        if let g = Self.match("(?:maximi[sz]e|full ?screen) (.+?)|make (.+?) (?:full ?screen|bigger|big)", t), let a = app(g[0] + g[1]) { return .arrange([.init(a, .full)]) }
        return nil
    }

    private func open(_ t: String) -> InstantCommand? {
        guard let g = Self.match("(?:open|launch|go to|bring up|pull up|switch to|start)(?: up)? (?:my |the )?(.+?)(?: app| website)?", t) else { return nil }
        let name = g[0]
        if let url = Self.sites[name].flatMap(URL.init) { return .openSite(name: name, url: url) }
        if let a = app(name) { return .openApp(a) }
        if name.range(of: #"^(?:[a-z0-9-]+\.)+(?:com|org|net|io|ai|co|dev|app|sg|tv|edu|gov)(?:/[a-z0-9/_-]*)?$"#, options: .regularExpression) != nil,
           let url = URL(string: "https://" + name) { return .openSite(name: name, url: url) }
        return nil
    }

    /// The installed app someone means: its exact name, a nickname, or the one app whose name ends that way.
    public func app(_ spoken: String) -> String? {
        let s = spoken.lowercased().replacingOccurrences(of: #"^(?:my|the) | app$| window$"#, with: "", options: .regularExpression)
        if let exact = apps.first(where: { $0.lowercased() == s }) { return exact }
        if let nick = Self.nicknames[s], apps.contains(nick) { return nick }
        let ends = apps.filter { $0.lowercased().hasSuffix(" " + s) }
        return ends.count == 1 ? ends[0] : nil
    }
}
