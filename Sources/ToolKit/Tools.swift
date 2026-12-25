import Foundation
import AppKit
import MacTools
import RemoteCore

// Tether's Mac tools, the same for every brain.
// Anything risky is checked with the person on their phone first, through Tether's socket.

let env = ProcessInfo.processInfo.environment
let request = env["TETHER_REQUEST"].flatMap(UUID.init)
let askFirst = env["TETHER_ASK_FIRST"] == "1"
let screen = Screen()

func ask(_ kind: String, _ text: String, _ detail: String = "", input: String? = nil) async -> HookAnswer {
    guard let request, let socket = env["TETHER_SOCKET"] else { return HookAnswer(allow: false) }
    return await withCheckedContinuation { c in
        DispatchQueue.global().async {
            c.resume(returning: HookClient.ask(HookQuestion(requestId: request, toolName: kind, summary: text, detail: detail, input: input), socketPath: socket, timeout: HookClient.defaultTimeout) ?? HookAnswer(allow: false))
        }
    }
}

func check(_ v: ActionGuard.Verdict, action: String) async throws {
    switch v {
    case .refuse(let why): throw ToolError(why)
    case .ask(let text): try await confirm(text)
    case .allow: if askFirst { try await confirm(action) }
    }
}

/// This typed path is deliberately separate from sensitive confirmations.
private func approveQuick(_ action: TrustableAction) async throws {
    guard askFirst else { return }
    let reply = await ask("tether.quick", action.rawValue)
    guard reply.allow else { throw ToolError("Permission denied. Stop here.") }
}

func confirm(_ text: String) async throws {
    let a = await ask("tether.confirm", text)
    guard a.allow else { throw ToolError(a.reason ?? "They said no. Stop here and don't try another way.") }
}

/// What a tool says, and shows.
public struct Seen: Sendable { public var text: String, picture: Data? }

/// Ask the parent immediately before a mutation. Only the Mac app sees user
/// input events. Revalidate old screen references after a pause.
func checkControl() async throws {
    try await screen.requireFreshTargets()
    let reply = await ask("tether.interaction", "")
    guard reply.allow else {
        await screen.invalidateTargets()
        throw ToolError(reply.reason ?? "Tether could not verify this request. Stop here.")
    }
}

func click(_ t: Screen.Target, double: Bool, right: Bool) async throws -> String {
    let name = t.label.isEmpty ? "this spot" : "“\(t.label)”"
    // A right-click only opens a menu; what's chosen from it is checked then.
    let verdict = right ? (t.bundleId.isEmpty ? .ask("Right-click something Tether can't identify?") : ActionGuard.app(t.bundleId)) : ActionGuard.click(label: t.label, role: t.role, bundleId: t.bundleId, double: double)
    try await check(verdict, action: "\(right ? "Right-click" : "Click") \(name)?")
    try await checkControl()
    try await screen.click(try await screen.recheck(t), double: double, right: right)
    return "\(right ? "Right-clicked" : "Clicked") \(name)."
}

let menuOpen = "A menu is open. Choose from it with click and its number, so it can be checked, or press escape to close it."

/// Every action goes through the same checks, alone or in a row.
func perform(_ s: ScreenStep) async throws -> String {
    switch s {
    case .click(let n, let double, let right): return try await click(try await screen.target(id: n), double: double, right: right)
    case .type(let t, let n, let replace):
        func allowed() async throws -> ActionGuard.Focus {
            let f = await screen.focused()
            guard f.role != "AXSecureTextField" else { throw ToolError("That's a password. Ask the person to type it.") }
            return f
        }
        if let n {
            // Clicking into a field can do something too.
            let field = try await screen.target(id: n)
            guard field.role != "AXSecureTextField" else { throw ToolError("That's a password. Ask the person to type it.") }
            if case .refuse(let why) = ActionGuard.app(field.bundleId) { throw ToolError(why) }
            guard field.role.contains("Text") || field.role.contains("Field") || field.role == "AXComboBox" else { throw ToolError("[\(n)] isn't a field.") }
            try await checkControl()
            try await screen.focus(id: n, replace: false)
        }
        let before = try await allowed()
        if ActionGuard.clean(t).contains("\n"), await screen.menuIsOpen() { throw ToolError(menuOpen) }
        try await check(ActionGuard.type(t, focus: before), action: "Type “\(t.prefix(200))”?")
        try await checkControl()
        guard try await allowed() == before else { throw ToolError("Something else came to the front, so nothing was typed. Read the screen again.") }
        if replace { try await screen.selectAll() }
        try await screen.type(t)
        return "Typed."
    case .press(let k):
        let before = await screen.focused()
        // Return or Space in an open menu chooses whatever is highlighted, which nothing has checked.
        if let code = try? Screen.parseKeys(k).0, [36, 49].contains(code), await screen.menuIsOpen() { throw ToolError(menuOpen) }
        try await check(ActionGuard.press(k, focus: before), action: "Press \(k)?")
        try await checkControl()
        guard await screen.focused() == before else { throw ToolError("Something else came to the front, so nothing was pressed. Read the screen again.") }
        try await screen.press(k)
        return "Pressed \(k)."
    case .scroll(let down, let amount):
        try await approveQuick(.scroll)
        try await checkControl()
        try await screen.scroll(down: down, amount: amount)
        return "Scrolled \(down ? "down" : "up")."
    case .wait:
        try await Task.sleep(for: .seconds(1))
        return "Waited."
    }
}

public struct Tool: @unchecked Sendable {
    public var name: String, about: String
    public var properties: [String: [String: Any]], required: [String]
    /// Returns text, a JPEG picture as `Data`, or both as `Seen`.
    public var run: @Sendable ([String: Any]) async throws -> Any
    init(name: String, about: String, properties: [String: [String: Any]], required: [String], run: @escaping @Sendable ([String: Any]) async throws -> Any) {
        self.name = name; self.about = about; self.properties = properties; self.required = required; self.run = run
    }
    public var schema: [String: Any] { ["type": "object", "properties": properties, "required": required] }
}

func str(_ d: String) -> [String: Any] { ["type": "string", "description": d] }
func text(_ i: [String: Any], _ k: String) throws -> String {
    guard let s = i[k] as? String, !s.isEmpty else { throw ToolError("\(k) is missing.") }
    return s
}
func number(_ i: [String: Any], _ k: String) -> Double? { (i[k] as? NSNumber)?.doubleValue ?? (i[k] as? String).flatMap(Double.init) }

/// Actions that can end the request themselves, as Freefall's planner does with "done".
let finishers: Set<String> = ["make_note", "open_search", "open_app", "quit_app", "open_website", "open_file", "arrange_windows", "music", "volume", "calendar_add", "click", "type_text", "press_keys", "scroll", "menu", "web_click", "web_type"]

public let tools: [Tool] = everyTool.filter {
    env["TETHER_AREA_ONLY"] == "1" ? $0.name == "look_region" : $0.name != "look_region"
}.map { finishers.contains($0.name) ? $0.finishing() : $0 }

extension Tool {
    func finishing() -> Tool {
        var t = self; let run = self.run
        t.properties["done"] = str("Only when this surely finishes what they asked and you don't need to see the result: your reply to them. Ends the request at once.")
        t.run = { i in
            let r = try await run(i)
            guard let done = (i["done"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !done.isEmpty else { return r }
            _ = await ask("tether.done", String(done.prefix(500)))
            return "Finished. Say nothing more."
        }
        return t
    }
}

let everyTool: [Tool] = personalTools + [
    Tool(name: "open_app", about: "Open an app, or bring it to the front.", properties: ["name": str("The app")], required: ["name"]) { "Opened \(try await Apps.open(try text($0, "name")))." },
    Tool(name: "quit_app", about: "Quit an app (it can still ask to save).", properties: ["name": str("The app")], required: ["name"]) { i in
        if askFirst { try await confirm("Quit \(try text(i, "name"))?") }
        return "Closed \(try Apps.quit(try text(i, "name")))."
    },
    Tool(name: "open_website", about: "Show a web page in the person's own browser, when they just want to see it.", properties: ["url": str("https://…")], required: ["url"]) { i in
        let u = try text(i, "url")
        guard let url = URL(string: u.contains("://") ? u : "https://" + u) else { throw ToolError("That isn't a web address.") }
        try Apps.openSite(url); return "Opened."
    },
    Tool(name: "make_note", about: "Make a new note in Notes with this text, and show it.", properties: ["text": str("What the note says; the first line is its title")], required: ["text"]) { i in
        let t = try text(i, "text")
        if askFirst { try await confirm("Make a note: “\(t.prefix(200))”?") }
        return try await InstantRunner.run(.note(t))
    },
    Tool(name: "open_search", about: "Show a Google search in the person's browser, or in the one they name.", properties: ["query": str("What to search for"), "app": str("Safari, Google Chrome…; their usual browser if left out")], required: ["query"]) { i in
        try await InstantRunner.run(.search(try text(i, "query"), app: i["app"] as? String))
    },
    Tool(name: "find_files", about: "Find the person's files by words in the name or contents, newest first.",
         properties: ["words": str("Words; empty for any file"), "days": ["type": "integer", "description": "Only files changed in the last N days"]], required: []) { try Apps.find($0["words"] as? String ?? "", days: number($0, "days").map { Int($0) }) },
    Tool(name: "open_file", about: "Open a document.", properties: ["path": str("The file")], required: ["path"]) { try Apps.openFile(try text($0, "path")); return "Opened." },
    Tool(name: "windows", about: "List open apps and windows.", properties: [:], required: []) { _ in Windows.list() },
    Tool(name: "arrange_windows", about: "Put app windows on the left half, right half or full screen.",
         properties: ["places": ["type": "array", "items": ["type": "object", "properties": ["app": str("The app"), "where": ["type": "string", "enum": ["left", "right", "full"]]], "required": ["app", "where"]]]], required: ["places"]) { i in
        let places = (i["places"] as? [[String: Any]] ?? []).compactMap { p -> InstantCommand.Placement? in
            guard let a = p["app"] as? String, let s = (p["where"] as? String).flatMap(InstantCommand.Slot.init) else { return nil }
            return .init(a, s)
        }
        guard !places.isEmpty, places.count <= 4 else { throw ToolError("Say which apps and where.") }
        try await checkControl()
        return try await Windows.arrange(places)
    },
    Tool(name: "music", about: "Control Spotify or Music. For a particular song or playlist, use the app itself with read_screen.", properties: ["do": ["type": "string", "enum": ["play", "pause", "next", "previous", "now_playing"]]], required: ["do"]) { i in
        let d = try text(i, "do")
        if d == "pause" { try await approveQuick(.pause) }
        return try InstantCommand.Media(rawValue: d).map(Media.control) ?? Media.nowPlaying()
    },
    Tool(name: "volume", about: "Change the Mac's volume.", properties: ["to": str("0 to 100, up, down, mute or unmute")], required: ["to"]) { i in
        let t = try text(i, "to")
        let v: InstantCommand.Volume? = switch t { case "up": .up; case "down": .down; case "mute": .mute; case "unmute": .unmute; default: Int(t).map { .set($0) } }
        guard let v else { throw ToolError("0 to 100, up, down, mute or unmute.") }
        if v == .mute { try await approveQuick(.mute) }
        return try Media.volume(v)
    },
    Tool(name: "calendar_events", about: "List calendar events, with ids for calendar_change.", properties: ["from": str("Like 2026-12-31 or 2026-12-31T15:00"), "to": str("Up to")], required: ["from", "to"]) { i in
        try await Calendars.list(try Calendars.interval(try text(i, "from"), try text(i, "to")), ids: true)
    },
    Tool(name: "calendar_add", about: "Add an event.", properties: ["title": str("Title"), "start": str("Like 2026-12-31T15:00"), "end": str("One hour later if left out"), "location": str("Place")], required: ["title", "start"]) { i in
        if askFirst { try await confirm("Add “\(try text(i, "title"))” to your calendar?") }
        return try await Calendars.add(title: try text(i, "title"), start: try text(i, "start"), end: i["end"] as? String, location: i["location"] as? String)
    },
    Tool(name: "calendar_change", about: "Move or delete one event. Asks the person first by itself.", properties: ["id": str("From calendar_events"), "delete": ["type": "boolean"], "start": str("New start"), "end": str("New end")], required: ["id"]) { i in
        let id = try text(i, "id"), delete = i["delete"] as? Bool ?? false
        guard delete || i["start"] is String || i["end"] is String else { throw ToolError("Say the new time, or delete.") }
        let what = try await Calendars.describe(id)
        try await confirm(delete ? "Delete \(what)?" : "Move \(what) to \(i["start"] as? String ?? "end at \(i["end"] as? String ?? "")")?")
        return try await Calendars.change(id, start: i["start"] as? String, end: i["end"] as? String, delete: delete)
    },
    Tool(name: "screen_context", about: "The active application, focused window and selected text. Use when asked about what's on screen or selected.", properties: [:], required: []) { _ in try await screen.context() },
    Tool(name: "read_screen", about: "What's in the front window, or an app's: its text, and numbered things to click. Try this before look.", properties: ["app": str("An open app; the front one if left out")], required: []) { try await screen.read(app: $0["app"] as? String) },
    Tool(name: "look_region", about: "Inspect the live area explicitly selected in this request. No coordinates needed. Do not substitute a full-screen capture.", properties: [:], required: []) { _ in
        let reply = await ask("tether.region", "")
        guard reply.allow, let text = reply.reason, let area = ScreenArea(request: text) else {
            throw ToolError("No area is selected. Ask the person to select again.")
        }
        return try await screen.look(selection: area)
    },
    Tool(name: "look", about: "A picture of the screen, for when read_screen isn't enough. Give x, y, width and height to see part of the last picture up close.",
         properties: ["x": ["type": "number"], "y": ["type": "number"], "width": ["type": "number"], "height": ["type": "number"]], required: []) { i in
        guard let w = number(i, "width"), let h = number(i, "height") else { return try await screen.look() }
        return try await screen.look(at: CGRect(x: number(i, "x") ?? 0, y: number(i, "y") ?? 0, width: w, height: h))
    },
    Tool(name: "click", about: "Click something by its number from read_screen, and read what comes next.", properties: ["number": ["type": "integer"], "double": ["type": "boolean"], "right": ["type": "boolean", "description": "Right-click, for its menu"]], required: ["number"]) { i in
        await screen.after(try await perform(.click(number: Int(number(i, "number") ?? -1), double: i["double"] as? Bool ?? false, right: i["right"] as? Bool ?? false)))
    },
    Tool(name: "click_at", about: "Click a point in the last picture from look, and get a new picture.", properties: ["x": ["type": "number"], "y": ["type": "number"], "double": ["type": "boolean"], "right": ["type": "boolean"]], required: ["x", "y"]) { i in
        guard let x = number(i, "x"), let y = number(i, "y") else { throw ToolError("x and y are missing.") }
        let said = try await click(try await screen.target(x: x, y: y), double: i["double"] as? Bool ?? false, right: i["right"] as? Bool ?? false)
        try await Task.sleep(for: .milliseconds(600))
        return Seen(text: said, picture: try? await screen.look())
    },
    Tool(name: "drag", about: "Drag one thing to another, by numbers from read_screen or points in the last picture. Gives a new picture.",
         properties: ["from": ["type": "integer"], "to": ["type": "integer"], "from_x": ["type": "number"], "from_y": ["type": "number"], "to_x": ["type": "number"], "to_y": ["type": "number"]], required: []) { i in
        func end(_ k: String) async throws -> Screen.Target {
            if let n = number(i, k) { return try await screen.target(id: Int(n)) }
            guard let x = number(i, k + "_x"), let y = number(i, k + "_y") else { throw ToolError("Say where to drag \(k).") }
            return try await screen.target(x: x, y: y)
        }
        let a = try await end("from"), b = try await end("to")
        // A drag that goes nowhere is a click, and clicks are checked as clicks.
        guard hypot(a.point.x - b.point.x, a.point.y - b.point.y) >= 12 else { throw ToolError("That's the same place. Use click instead.") }
        try await check(ActionGuard.drag(from: a.label, fromApp: a.bundleId, to: b.label, toApp: b.bundleId), action: "Drag “\(a.label)” to “\(b.label)”?")
        try await checkControl()
        try await screen.drag(try await screen.recheck(a), to: try await screen.recheck(b))
        try await Task.sleep(for: .milliseconds(500))
        return Seen(text: "Dragged.", picture: try? await screen.look())
    },
    Tool(name: "menu", about: "Choose something from an app's menu bar, like [\"File\", \"Export as PDF…\"], and read what comes next. Give part of the path to see what's in that menu, or none to see the menus.",
         properties: ["path": ["type": "array", "items": ["type": "string"]], "app": str("An open app; the front one if left out")], required: []) { i in
        let app = i["app"] as? String, m = try await screen.menu(i["path"] as? [String] ?? [], app: app)
        guard let path = m.path else { return m.choices }
        try await check(ActionGuard.menu(path: path, bundleId: m.bundleId), action: "Choose \(path.joined(separator: " > ")) in \(m.appName)?")
        try await checkControl()
        try await screen.choose(path, in: m.pid, bundleId: m.bundleId)
        return await screen.after("Chose \(path.joined(separator: " > ")).")
    },
    Tool(name: "type_text", about: "Type into a field, and read what comes next.", properties: ["text": str("What to type"), "number": ["type": "integer", "description": "The field; the one in use if left out"], "replace": ["type": "boolean", "description": "Instead of what's there now"]], required: ["text"]) { i in
        await screen.after(try await perform(.type(text: try text(i, "text"), number: number(i, "number").map { Int($0) }, replace: i["replace"] as? Bool ?? false)))
    },
    Tool(name: "press_keys", about: "Press a key or shortcut, and read what comes next.", properties: ["keys": str("Like return, cmd+c, shift+tab")], required: ["keys"]) { i in
        let k = try text(i, "keys")
        _ = try Screen.parseKeys(k)
        return await screen.after(try await perform(.press(k)))
    },
    Tool(name: "scroll", about: "Scroll the front window, and read what comes next.", properties: ["direction": ["type": "string", "enum": ["up", "down"]], "amount": ["type": "integer", "description": "1 to 20; 5 is about a page"]], required: ["direction"]) { i in
        await screen.after(try await perform(.scroll(down: try text(i, "direction") == "down", amount: Int(number(i, "amount") ?? 5))))
    },
    Tool(name: "do_steps", about: "Do up to \(ScreenStep.most) things in a row, then read the screen. Numbers are from the last read_screen, so stop the list where the screen changes enough to need new ones.",
         properties: ["steps": ["type": "array", "items": ["type": "object", "properties": [
            "do": ["type": "string", "enum": ["click", "type", "press", "scroll", "wait"]], "number": ["type": "integer", "description": "What to click, or the field to type in"], "text": ["type": "string"],
            "replace": ["type": "boolean"], "keys": ["type": "string"], "direction": ["type": "string", "enum": ["up", "down"]], "double": ["type": "boolean"], "right": ["type": "boolean"]], "required": ["do"]]]], required: ["steps"]) { i in
        let steps = try ScreenStep.parse(i["steps"] as? [[String: Any]] ?? [])
        var did: [String] = []
        for (n, s) in steps.enumerated() {
            do { did.append(try await perform(s)) } catch {
                // What's already done matters for what to do next.
                throw ToolError("Step \(n + 1) didn't work: \(error)" + (did.isEmpty ? "" : "\nBefore that: " + did.joined(separator: " ")) + (n + 1 < steps.count ? "\nThe steps after it weren't done." : ""))
            }
            if n + 1 < steps.count { try await Task.sleep(for: .milliseconds(120)) }
        }
        return await screen.after(did.joined(separator: " "))
    },
    Tool(name: "ask_user", about: "Ask the person on their phone and wait (about two minutes). To check something is all right, use options like \"Send it\" and \"Don't\".", properties: ["question": str("One short sentence"), "options": ["type": "array", "items": ["type": "string"], "description": "2 to 5 short answers"]], required: ["question", "options"]) { i in
        let options = (i["options"] as? [String] ?? []).filter { !$0.isEmpty }
        guard (2...6).contains(options.count), let d = try? JSONEncoder().encode(options) else { throw ToolError("Give 2 to 5 options.") }
        let a = await ask("tether.ask", try text(i, "question"), String(decoding: d, as: UTF8.self))
        return a.allow ? "They chose: \(a.reason ?? "")" : (a.reason ?? "They didn't answer. Stop here.")
    },

    Tool(name: "remember", about: "Keep a fact about the person for later: their name, people, places, likes. One short sentence.", properties: ["fact": str("Like: My sister is called Mei")], required: ["fact"]) { i in
        let a = await ask("tether.memory", "", "", input: try text(i, "fact"))
        guard a.allow else { throw ToolError(a.reason ?? "Not remembered.") }
        return a.reason ?? "Remembered."
    },
    Tool(name: "add_routine", about: "Do something at set times, as if they asked then. The person confirms it on their phone.",
         properties: ["name": str("A few words"), "ask": str("The request, in their words; under 200 characters"), "time": str("24-hour, like 08:30"), "days": ["type": "array", "items": ["type": "integer"], "description": "1 Sunday … 7 Saturday; leave out for every day"]],
         required: ["name", "ask", "time"]) { i in
        let t = try text(i, "time").split(separator: ":").compactMap { Int($0) }
        guard t.count == 2, (0..<24).contains(t[0]), (0..<60).contains(t[1]) else { throw ToolError("Give the time like 08:30.") }
        let r = Routine(name: try text(i, "name"), ask: try text(i, "ask"), hour: t[0], minute: t[1], days: Set((i["days"] as? [Int] ?? []).filter((1...7).contains)))
        guard let d = try? JSONEncoder().encode(r) else { throw ToolError("Couldn't add it.") }
        let a = await ask("tether.routine", "", "", input: String(decoding: d, as: UTF8.self))
        guard a.allow else { throw ToolError(a.reason ?? "Not added.") }
        return a.reason ?? "Added."
    },

    // MARK: Websites, through Tether for Chrome

    Tool(name: "web_open", about: "Open a page in Chrome and read it. To search the web, open https://www.google.com/search?q=…", properties: ["url": str("https://…")], required: ["url"]) { i in
        let u = try text(i, "url")
        guard let c = URLComponents(string: u.contains("://") ? u : "https://" + u), ["http", "https"].contains(c.scheme?.lowercased()), !(c.host ?? "").isEmpty, c.user == nil, let url = c.url else { throw ToolError("Only web pages.") }
        return try await web.open(url.absoluteString)
    },
    Tool(name: "web_read", about: "Read the web page in use (or the one on screen): its text, and numbered things to click. Only what's near the screen; scroll for more.", properties: [:], required: []) { _ in try await web.read() },
    Tool(name: "web_click", about: "Click something on the page by its number from web_read, and read what comes next.", properties: ["number": ["type": "integer"]], required: ["number"]) { i in
        let n = Int(number(i, "number") ?? -1), t = try await web.describe(n)
        try await check(WebGuard.click(t), action: "Click “\(t.name)” on \(t.site)?")
        return try await web.click(n, t)
    },
    Tool(name: "web_type", about: "Fill in a field on the page by its number. Set enter to search or send.", properties: ["number": ["type": "integer"], "text": str("What to type"), "enter": ["type": "boolean"]], required: ["number", "text"]) { i in
        let n = Int(number(i, "number") ?? -1), t = try await web.describe(n), words = i["text"] as? String ?? "", enter = i["enter"] as? Bool ?? false
        try await check(WebGuard.type(t, words, enter: enter), action: "Type “\(words.prefix(200))” on \(t.site)?")
        return try await web.type(n, t, words, enter: enter)
    },
    Tool(name: "web_scroll", about: "Scroll the page and read it.", properties: ["direction": ["type": "string", "enum": ["up", "down"]]], required: ["direction"]) { i in try await web.scroll(down: try text(i, "direction") == "down") },
    Tool(name: "web_back", about: "Go back a page and read it.", properties: [:], required: []) { _ in try await web.back() },
    Tool(name: "web_close", about: "Close the tab you opened, once it's no use to the person.", properties: [:], required: []) { _ in try await web.close() },
]
