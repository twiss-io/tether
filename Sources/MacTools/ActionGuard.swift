import Foundation

/// What to check with the person before doing, even when Tether doesn't ask about anything else:
/// buying, sending, deleting, and places where a click or keystroke can do anything.
public enum ActionGuard {
    public enum Verdict: Equatable, Sendable { case allow, ask(String), refuse(String) }

    static let risky = try! NSRegularExpression(pattern: #"\b(buy|purchase|order now|place (?:your )?order|checkout|check out|pay|pay now|donate|subscribe|bid|book now|reserve|transfer|withdraw|send|reply all|post|publish|tweet|submit|confirm|delete|remove|trash|erase|discard|empty|reset|uninstall|unsubscribe|sign out|log out|shut down|restart|lock screen|force quit|deactivate|close account|merge|deploy|install|allow|authorize|grant|accept)\b"#, options: .caseInsensitive)

    /// Something with this name. `content`: a link or text, where a long name is what it's about ("How to send money"), not what it does.
    public static func isRisky(label: String, content: Bool = false) -> Bool {
        let l = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if content, l.count > 48 { return false }
        return risky.firstMatch(in: l, range: NSRange(l.startIndex..., in: l)) != nil
    }

    /// Passwords and keys: never read, clicked or typed in.
    public static let secrets: Set<String> = ["com.apple.keychainaccess", "com.apple.Passwords", "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop",
                                              "com.dashlane.Dashlane", "com.lastpass.LastPass", "org.keepassxc.keepassxc", "com.apple.systempreferences.passwords"]
    /// Where typing can run programs.
    static let runners: Set<String> = ["com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty", "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm",
                                       "co.zeit.hyper", "com.apple.ScriptEditor2", "com.apple.Automator", "com.apple.shortcuts", "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.vscodium",
                                       "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf", "com.apple.dt.Xcode", "dev.zed.Zed", "com.sublimetext.4", "com.panic.Nova",
                                       "com.runningwithcrayons.Alfred", "com.raycast.macos", "com.apple.Spotlight"]
    private static let runnerPrefixes = ["com.jetbrains.", "com.google.android.studio"]
    static let messengers: Set<String> = ["com.apple.MobileSMS", "com.apple.mail", "com.tinyspeck.slackmacgap", "net.whatsapp.WhatsApp", "ru.keepcoder.Telegram", "com.tdesktop.Telegram",
                                          "com.hnc.Discord", "com.microsoft.teams2", "com.microsoft.Outlook", "com.facebook.archon", "jp.naver.line.mac", "org.whispersystems.signal-desktop",
                                          "com.anthropic.claudefordesktop", "com.openai.chat"]
    /// Ordinary apps, where typing is just typing. Anywhere else is checked first.
    static let ordinary: Set<String> = ["com.apple.Notes", "com.apple.TextEdit", "com.apple.finder", "com.apple.iCal", "com.apple.reminders", "com.apple.AddressBook", "com.apple.Maps", "com.apple.Music",
                                        "com.spotify.client", "com.apple.Photos", "com.apple.Preview", "com.apple.freeform", "com.apple.calculator", "com.apple.iWork.Pages", "com.apple.iWork.Numbers",
                                        "com.apple.iWork.Keynote", "com.microsoft.Word", "com.microsoft.Excel", "com.microsoft.Powerpoint", "com.apple.Safari", "com.google.Chrome", "company.thebrowser.Browser",
                                        "org.mozilla.firefox", "com.microsoft.edgemac", "com.brave.Browser", "notion.id", "md.obsidian"]

    static let browsers: Set<String> = ["com.apple.Safari", "com.google.Chrome", "company.thebrowser.Browser", "org.mozilla.firefox", "com.microsoft.edgemac", "com.brave.Browser"]

    /// What the keyboard goes to.
    public struct Focus: Sendable, Equatable {
        public var role: String, bundleId: String
        public init(role: String = "", bundleId: String) { self.role = role; self.bundleId = bundleId }
    }

    /// Exactly what gets typed: one kind of line break, no control characters.
    public static func clean(_ text: String) -> String {
        let t = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").replacingOccurrences(of: "\u{2028}", with: "\n").replacingOccurrences(of: "\u{2029}", with: "\n").replacingOccurrences(of: "\u{85}", with: "\n")
        return String(String.UnicodeScalarView(t.prefix(4000).unicodeScalars.filter { $0 == "\n" || !CharacterSet.controlCharacters.contains($0) }))
    }

    /// An address that could run something rather than show a page, however it's spaced out.
    static func runsSomething(_ address: String) -> Bool {
        let tight = String(String.UnicodeScalarView(address.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.controlCharacters.contains($0) })).lowercased()
        return ["javascript:", "data:", "vbscript:", "file:", "blob:", "chrome:", "view-source:"].contains { tight.hasPrefix($0) }
    }

    /// One line break, at the very end.
    public static func isOneLine(_ text: String) -> Bool { text.hasSuffix("\n") && !text.dropLast().contains("\n") }

    static func isRunner(_ id: String) -> Bool { runners.contains(id) || runnerPrefixes.contains { id.hasPrefix($0) } }

    /// Any click in this app.
    public static func app(_ id: String) -> Verdict {
        if secrets.contains(id) { return .refuse("Tether doesn't touch password apps.") }
        if isRunner(id) { return .refuse("Tether doesn't click or type in terminals, code editors or launchers. Coding jobs go to Claude Code instead.") }
        if id == "com.apple.systempreferences" { return .ask("Change something in System Settings?") }
        return .allow
    }

    /// Something in an app's menu bar, by its path: File, Export, PDF.
    public static func menu(path: [String], bundleId: String) -> Verdict {
        let place = app(bundleId)
        guard place == .allow else { return place }
        let names = path.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let first = names.first, let last = names.last, !last.isEmpty else { return .refuse("Say which menu.") }
        // The Apple menu locks, restarts and logs out, which would cut the phone off. Services run other programs.
        if first.lowercased() == "apple" || first == "\u{F8FF}" { return .refuse("Tether doesn't use the Apple menu.") }
        if names.contains(where: { $0.lowercased() == "services" }) { return .refuse("Tether doesn't use the Services menu.") }
        let whole = names.joined(separator: " > ")
        if browsers.contains(bundleId), whole.range(of: "develop|javascript|inspect|console", options: [.regularExpression, .caseInsensitive]) != nil { return .refuse("Tether doesn't use developer tools.") }
        if bundleId == "com.apple.finder", names.contains(where: { $0.lowercased().hasPrefix("open") }) { return .ask("Choose \(whole.prefix(100)) in Finder? It may run something.") }
        return isRisky(label: whole) || last.lowercased().hasPrefix("quit") ? .ask("Choose \(whole.prefix(100))?") : .allow
    }

    /// Dropping something can open, move, send or delete it, depending on what it lands on.
    public static func drag(from: String, fromApp: String, to: String, toApp: String) -> Verdict {
        for id in [fromApp, toApp] { let place = app(id); if place != .allow { return place } }
        let what = "Drag \(from.isEmpty ? "this" : "“\(from.prefix(60))”") to \(to.isEmpty ? "that spot" : "“\(to.prefix(60))”")?"
        for (label, id) in [(from, fromApp), (to, toApp)] where browsers.contains(id) && label.range(of: "develop|javascript|inspect|console", options: [.regularExpression, .caseInsensitive]) != nil {
            return .refuse("Tether doesn't use developer tools.")
        }
        if from.isEmpty || to.isEmpty || fromApp.isEmpty || toApp.isEmpty || fromApp != toApp || fromApp == "com.apple.finder" || isRisky(label: from) || isRisky(label: to) { return .ask(what) }
        return .allow
    }

    /// `blank`: nothing says what's there.
    public static func click(label: String, role: String, bundleId: String, double: Bool = false) -> Verdict {
        let place = app(bundleId)
        guard place == .allow else { return place }
        if bundleId.isEmpty { return .ask("Click something Tether can't identify?") }
        // Opening something in Finder can run it.
        if bundleId == "com.apple.finder", double || label.lowercased().hasPrefix("open") { return .ask("Open “\(label.prefix(80))” from Finder?") }
        if browsers.contains(bundleId), label.range(of: "developer|javascript|inspect|console", options: [.regularExpression, .caseInsensitive]) != nil, role != "AXLink" { return .refuse("Tether doesn't use developer tools.") }
        if role == "AXStaticText" || role == "AXHeading" { return .allow }        // only read
        if label.isEmpty, !role.contains("Text"), role != "AXComboBox" { return .ask("Click something that has no name?") }
        return isRisky(label: label, content: role == "AXLink" || role == "AXCell") ? .ask("Click “\(label.prefix(80))”?") : .allow
    }

    public static func type(_ text: String, focus: Focus) -> Verdict {
        let bundleId = focus.bundleId
        let typed = clean(text)
        if browsers.contains(bundleId), runsSomething(typed) { return .refuse("Only web addresses.") }
        if typed != text || typed.contains("\n") {
            let v = press("return", focus: focus)
            if v != .allow { return v }
        }
        return typing(in: bundleId)
    }

    private static func typing(in id: String) -> Verdict {
        let place = app(id)
        guard place == .allow else { return place }
        return ordinary.contains(id) || messengers.contains(id) ? .allow : .ask("Type in an app Tether doesn't know?")
    }

    /// Return sends a message in chat and mail apps; ⌘Return sends or submits almost anywhere; ⌘⌫ deletes.
    public static func press(_ keys: String, focus: Focus) -> Verdict {
        let bundleId = focus.bundleId
        let place = typing(in: bundleId)
        guard place == .allow else { return place }
        let parts = keys.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        let key = parts.last ?? "", mods = Set(parts.dropLast())
        let cmd = !mods.isDisjoint(with: ["cmd", "command"]), ctrl = !mods.isDisjoint(with: ["ctrl", "control"])
        // Lock, log out and Force Quit: the phone would lose the Mac. (Freefall's rule.)
        if key == "q", cmd, ctrl || mods.contains("shift") { return .refuse("Tether doesn't lock the Mac or log out.") }
        if key == "esc" || key == "escape", cmd { return .refuse("Tether doesn't force apps to quit.") }
        if key == "q", cmd { return .ask("Press \(keys) to quit this app?") }
        if key == "space", cmd || ctrl || !mods.isDisjoint(with: ["opt", "option", "alt"]) { return .refuse("Tether doesn't open launchers. Use open_app.") }
        if key == "return" || key == "enter", cmd || ctrl || messengers.contains(bundleId) { return .ask("Press \(keys) to send this?") }
        if key == "delete" || key == "backspace", cmd { return .ask("Press \(keys) to delete this?") }
        if bundleId == "com.apple.finder", cmd, ["o", "down"].contains(key) { return .ask("Open this from Finder?") }       // could be a program
        if browsers.contains(bundleId) {
            if cmd, !mods.isDisjoint(with: ["opt", "option", "alt"]), ["i", "j", "c", "u", "k"].contains(key) { return .refuse("Tether doesn't use developer tools.") }
            // Return and Space press whatever has the focus. Harmless in a search box or address bar; Space on the page itself scrolls or pauses.
            if cmd, key == "l" { return .refuse("Use open_website for addresses.") }
            // Return and Space press whatever has the focus, and what a page says has it can't be trusted. Space on the page itself scrolls or pauses.
            if ["return", "enter"].contains(key) || key == "space" && focus.role != "AXWebArea" {
                return .ask("Press \(keys) on this web page? It may send or confirm something.")
            }
        }
        return .allow
    }

    /// Opening one of these runs it.
    static let runnable: Set<String> = ["app", "command", "sh", "zsh", "bash", "tool", "terminal", "workflow", "scpt", "applescript", "pkg", "mpkg", "dmg",
                                        "py", "rb", "pl", "js", "jar", "action", "shortcut", "mobileconfig", "prefpane", "inetloc", "webloc", "fileloc"]
    public static func openFile(_ path: String) -> Verdict {
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        if runnable.contains(url.pathExtension.lowercased()) { return .refuse("That file would run as a program, so Tether won't open it.") }
        var dir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &dir), !dir.boolValue, FileManager.default.isExecutableFile(atPath: url.path) {
            return .refuse("That file would run as a program, so Tether won't open it.")
        }
        return .allow
    }
}
