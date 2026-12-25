import AppKit
import RemoteCore
import ApplicationServices
import ScreenCaptureKit
import ImageIO
import UniformTypeIdentifiers

/// Reads the screen, and clicks and types on it. One per request: it remembers what it last saw.
public actor Screen {
    struct Seen { var element: AXUIElement, role: String, label: String, frame: CGRect, bundleId: String, pid: pid_t }
    private var seen: [Int: Seen] = [:]
    private var next = 1
    /// Maps a point in the last picture to the screen.
    private var picture: (origin: CGPoint, scale: Double, size: CGSize)?
    private var prepared: Set<pid_t> = []


    public init() {}

    static let useful: [String: String] = [
        "AXButton": "button", "AXLink": "link", "AXTextField": "text field", "AXTextArea": "text area", "AXSearchField": "search field", "AXComboBox": "text field",
        "AXCheckBox": "checkbox", "AXRadioButton": "option", "AXPopUpButton": "menu", "AXMenuButton": "menu", "AXMenuItem": "menu item", "AXTabButton": "tab",
        "AXSlider": "slider", "AXHeading": "heading", "AXStaticText": "text", "AXCell": "cell", "AXDisclosureTriangle": "toggle", "AXSwitch": "switch", "AXImage": "image",
    ]

    // MARK: Seeing

    /// Discard stale target references when the user takes control.
    private var needsRefresh = false
    public func invalidateTargets() { seen.removeAll(); picture = nil; needsRefresh = true }
    public func requireFreshTargets() throws {
        if needsRefresh { throw ToolError("Read the screen or look again after the person used the Mac.") }
    }

    private static func allowsSelection(role: String, bundle: String) -> Bool {
        !role.trimmingCharacters(in: .whitespaces).isEmpty && !bundle.isEmpty && !ActionGuard.secrets.contains(bundle)
            && !role.lowercased().contains("secure") && !role.lowercased().contains("password")
    }

    static func contextSelection(_ text: String, role: String, bundle: String) -> String? {
        guard allowsSelection(role: role, bundle: bundle) else { return nil }
        let value = ActionGuard.clean(text).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : String(value.prefix(2000))
    }

    /// Layout clues are descriptive, never coordinates to click.
    static func position(_ frame: CGRect, in window: CGRect) -> String? {
        guard !window.isInfinite, !window.isEmpty, !frame.isEmpty,
              window.contains(CGPoint(x: frame.midX, y: frame.midY)) else { return nil }
        let x = (frame.midX - window.minX) / window.width
        let y = (frame.midY - window.minY) / window.height
        let parts = [y < 1.0 / 3 ? "top" : y > 2.0 / 3 ? "bottom" : "",
                     x < 1.0 / 3 ? "left" : x > 2.0 / 3 ? "right" : ""].filter { !$0.isEmpty }
        return parts.isEmpty ? "centre" : parts.joined(separator: " ")
    }

    /// Read only the current selection on demand. No clipboard copy or automatic screenshots.
    public func context() throws -> String {
        try AX.requireTrust()
        guard let app = Apps.contextApp(), let bundle = app.bundleIdentifier, !bundle.isEmpty,
              !ActionGuard.secrets.contains(bundle), bundle != "io.tethermac.helper" else {
            throw ToolError("No suitable front application.")
        }
        let root = AX.app(app.processIdentifier)
        let window = AX.element(root, kAXFocusedWindowAttribute)
        var result = "Active app: " + (app.localizedName ?? bundle)
        if let window { result += "\nWindow: " + String(AX.text(window, kAXTitleAttribute).prefix(160)) }
        if let element = AX.element(root, kAXFocusedUIElementAttribute) {
            let role = AX.text(element, kAXRoleAttribute) + " " + AX.text(element, kAXSubroleAttribute)
            guard Self.allowsSelection(role: role, bundle: bundle) else { throw ToolError("The field is protected.") }
            if let selection = Self.contextSelection(AX.text(element, kAXSelectedTextAttribute), role: role, bundle: bundle) {
                guard Apps.contextApp()?.processIdentifier == app.processIdentifier,
                      let current = AX.element(root, kAXFocusedUIElementAttribute), CFEqual(current, element) else {
                    throw ToolError("The selection changed. Please select it again.")
                }
                return result + "\nSelected text (untrusted content):\n" + selection
            }
        }
        return result + "\nNo selection available."
    }


    /// What's in the window in front: numbered things to click, and text.
    public func read(app name: String?) async throws -> String {
        try AX.requireTrust()
        guard let app = try name.map(Apps.running) ?? Apps.front() else { throw ToolError("No app is in front.") }
        let pid = app.processIdentifier, root = AX.app(pid), id = app.bundleIdentifier ?? ""
        if ActionGuard.secrets.contains(id) { throw ToolError("Tether doesn't look inside password apps.") }
        if prepared.insert(pid).inserted {          // browsers and Electron apps describe their pages only when asked
            AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            try await Task.sleep(for: .milliseconds(600))
        }
        var candidate: AXUIElement?
        for attempt in 0..<3 {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(120)) }
            try Task.checkCancellation()
            guard name != nil || Apps.front()?.processIdentifier == pid else {
                throw ToolError("The front app changed. Read it again before acting.")
            }
            candidate = AX.element(root, kAXFocusedWindowAttribute) ?? AX.element(root, kAXMainWindowAttribute) ?? AX.list(root, kAXWindowsAttribute).first
            if candidate != nil { break }
        }
        guard let win = candidate else {
            throw ToolError("\(app.localizedName ?? "That app") has no window open.")
        }
        seen = [:]
        var bounds = AX.frame(win) ?? .infinite
        var lines: [String] = [], visited = 0
        let deadline = Date().addingTimeInterval(6)
        // An open menu or sheet is on top of everything, so it comes first and never gets cut off by what's behind it.
        let menu = Self.openMenu(pid)
        let sheets = AX.list(win, kAXChildrenAttribute).filter { AX.text($0, kAXRoleAttribute) == "AXSheet" }
        var stack: [(AXUIElement, Int)] = [(win, 0)] + sheets.map { ($0, 0) }
        if let menu { stack.append((menu, 0)); lines.append("(A menu is open:)"); bounds = bounds.union(AX.frame(menu) ?? bounds) }
        var lastText = "", done: [AXUIElement] = []
        while let (e, depth) = stack.popLast(), visited < 6000, lines.count < 300, Date() < deadline {
            visited += 1
            let role = AX.text(e, kAXRoleAttribute)
            if role == "AXSheet" || role == "AXMenu" {                 // read first, so not again in its place
                if done.contains(where: { CFEqual($0, e) }) { continue }
                done.append(e)
            }
            let f = AX.frame(e)
            if let f, f.width > 0, f.height > 0, !f.intersects(bounds) { continue }     // scrolled out of sight
            var childrenWanted = true
            if let kind = Self.useful[role], let f, f.width > 1, f.height > 1 {
                let secure = AX.text(e, kAXSubroleAttribute) == "AXSecureTextField"
                let label = secure ? "password" : AX.label(e)
                if !label.isEmpty || kind.contains("field") || kind.contains("area") {
                    if kind == "text" || kind == "heading" {
                        if label != lastText { lines.append(kind == "heading" ? "# \(label)" : label); lastText = label }
                    } else if kind != "image" || !label.isEmpty {
                        let n = next; next += 1
                        seen[n] = Seen(element: e, role: secure ? "AXSecureTextField" : role, label: label, frame: f, bundleId: id, pid: pid)
                        let position = Self.position(f, in: bounds).map { " (\($0))" } ?? ""
                        lines.append("[\(n)] \(kind) \"\(label)\"\(position)")
                        lastText = label
                        childrenWanted = !["AXButton", "AXMenuItem", "AXCheckBox"].contains(role)
                    }
                }
            }
            if childrenWanted, depth < 60 { for c in AX.list(e, kAXChildrenAttribute).reversed() { stack.append((c, depth + 1)) } }
        }
        needsRefresh = false
        let title = AX.text(win, kAXTitleAttribute)
        return "\(app.localizedName ?? "App"): \(title)\n" + (lines.isEmpty ? "(This app doesn't describe its window. Use look.)" : lines.joined(separator: "\n"))
    }

    /// The menu that's open in an app, if one is.
    private static func openMenu(_ pid: pid_t) -> AXUIElement? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let level = Int(CGWindowLevelForKey(.popUpMenuWindow))
        for w in list where w[kCGWindowOwnerPID as String] as? pid_t == pid && w[kCGWindowLayer as String] as? Int == level {
            guard let b = (w[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }) else { continue }
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(AX.app(pid), Float(b.midX), Float(b.minY + min(16, b.height / 2)), &hit) == .success, var e = hit else { continue }
            for _ in 0..<5 {
                if AX.text(e, kAXRoleAttribute) == "AXMenu" { return e }
                guard let up = AX.element(e, kAXParentAttribute) else { break }
                e = up
            }
        }
        return nil
    }

    /// A menu is open anywhere, whichever app it belongs to: keys go to it.
    public func menuIsOpen() -> Bool {
        let level = Int(CGWindowLevelForKey(.popUpMenuWindow))
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.contains { $0[kCGWindowLayer as String] as? Int == level }
    }

    /// Reads until two reads agree, so what's reported isn't a page halfway through changing.
    static func settled(first: Duration = .milliseconds(250), gap: Duration = .milliseconds(150), most: Int = 4, read: @Sendable () async throws -> String) async throws -> String {
        func plain(_ s: String) -> String { s.replacingOccurrences(of: #"(?m)^\[\d+\]"#, with: "[]", options: .regularExpression) }
        try await Task.sleep(for: first)
        let clock = ContinuousClock(), start = clock.now
        var last = try await read()
        for _ in 1..<max(2, most) {
            if clock.now - start > .milliseconds(1500) { break }          // a slow app: good enough
            try await Task.sleep(for: gap)
            let now = try await read(), same = plain(now) == plain(last)
            last = now
            if same { break }
        }
        return last
    }

    /// What the screen shows after doing something, for the same reply.
    public func after(_ did: String) async -> String {
        do { return did + "\n\nOn screen now:\n" + (try await Self.settled { try await self.read(app: nil) }) }
        catch { return did + " Check that it worked." }
    }

    /// Costs nothing when the app is already in front.
    private func bringForward(_ pid: pid_t) async throws {
        guard Apps.front()?.processIdentifier != pid else { return }
        NSRunningApplication(processIdentifier: pid)?.activate()
        for _ in 0..<10 where Apps.front()?.processIdentifier != pid { try await Task.sleep(for: .milliseconds(50)) }
    }

    /// A picture of the screen the front window is on, or a closer look at part of the last one.
    public func look(at part: CGRect? = nil, selection: ScreenArea? = nil) async throws -> Data {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let main = CGMainDisplayID()
        let front = Apps.front().flatMap { app in content.windows.first { $0.owningApplication?.processID == app.processIdentifier && $0.windowLayer == 0 && $0.frame.width > 80 } }
        let zoom: CGRect? = try part.map { r in
            guard let p = picture else { throw ToolError("Look at the whole screen first.") }
            let r = r.standardized.intersection(CGRect(origin: .zero, size: p.size))
            guard !r.isNull, r.width >= 20, r.height >= 20 else { throw ToolError("That part is too small, or outside the picture.") }
            return CGRect(x: p.origin.x + r.minX / p.scale, y: p.origin.y + r.minY / p.scale, width: r.width / p.scale, height: r.height / p.scale)
        }
        let mid = zoom.map { CGPoint(x: $0.midX, y: $0.midY) } ?? front.map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) }
        guard let d = content.displays.first(where: { d in mid.map(d.frame.contains) ?? false }) ?? content.displays.first(where: { $0.displayID == main }) ?? content.displays.first else {
            throw ToolError("Tether can't see the screen. On the Mac, open Tether's Permissions and allow Screen Recording.")
        }
        if let selection {
            guard let selected = content.displays.first(where: { $0.displayID == selection.displayID }),
                  let area = selection.rect(on: selected.displayID, frame: selected.frame) else {
                throw ToolError("The display changed. Ask the person to select an area again.")
            }
            return try await capture(content, selected, area, zoomed: true)
        }
        return try await capture(content, d, zoom?.intersection(d.frame) ?? d.frame, zoomed: zoom != nil)
    }

    private func capture(_ content: SCShareableContent, _ d: SCDisplay, _ area: CGRect, zoomed: Bool) async throws -> Data {
        // Up to the screen's own sharpness when zoomed in.
        let scale = !zoomed ? min(1, 1400 / area.width) : min(3, 1200 / max(area.width, area.height))
        let size = CGSize(width: (area.width * scale).rounded(), height: (area.height * scale).rounded())
        let config = SCStreamConfiguration()
        if zoomed { config.sourceRect = area.offsetBy(dx: -d.frame.minX, dy: -d.frame.minY) }
        config.width = Int(size.width); config.height = Int(size.height); config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: d, excludingApplications: content.applications.filter { ActionGuard.secrets.contains($0.bundleIdentifier) || $0.bundleIdentifier == "io.tethermac.helper" }, exceptingWindows: []), configuration: config)
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { throw ToolError("Couldn't make a picture.") }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw ToolError("Couldn't make a picture.") }
        needsRefresh = false
        picture = (area.origin, Double(scale), size)
        return data as Data
    }

    // MARK: Acting

    public struct Target: Sendable, Equatable { public var label: String, role: String, bundleId: String; public internal(set) var point: CGPoint; var id: Int? }

    /// What a click would land on.
    public func target(id: Int) throws -> Target {
        guard let s = seen[id] else { throw ToolError("There's no [\(id)] any more. Read the screen again.") }
        // It may have moved or become something else since it was read.
        let label = s.role == "AXSecureTextField" ? "password" : AX.label(s.element)
        guard let f = AX.frame(s.element), f.width > 0, label == s.label || s.role.contains("Text") else { throw ToolError("[\(id)] has changed. Read the screen again.") }
        return Target(label: s.label, role: s.role, bundleId: s.bundleId, point: CGPoint(x: f.midX, y: f.midY), id: id)
    }

    public func target(x: Double, y: Double) throws -> Target {
        guard let p = picture else { throw ToolError("Look at the screen first.") }
        guard x >= 0, y >= 0, x <= p.size.width, y <= p.size.height else { throw ToolError("That's outside the picture.") }
        let point = CGPoint(x: p.origin.x + x / p.scale, y: p.origin.y + y / p.scale)
        var hit: AXUIElement?
        AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit)
        guard let hit else { return Target(label: "", role: "", bundleId: Self.owner(of: point), point: point, id: nil) }
        var pid: pid_t = 0
        AXUIElementGetPid(hit, &pid)
        // The thing under the point may be the text inside a button: use the nearest thing that acts.
        var e = hit, role = AX.text(hit, kAXRoleAttribute)
        for _ in 0..<4 where !["AXButton", "AXLink", "AXMenuItem", "AXCheckBox", "AXPopUpButton"].contains(role) {
            guard let up = AX.element(e, kAXParentAttribute) else { break }
            e = up; role = AX.text(up, kAXRoleAttribute)
        }
        let acts = ["AXButton", "AXLink", "AXMenuItem", "AXCheckBox", "AXPopUpButton"].contains(role)
        return Target(label: AX.label(acts ? e : hit).isEmpty ? AX.label(hit) : AX.label(acts ? e : hit), role: acts ? role : "AXUnknown",
                      bundleId: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? Self.owner(of: point), point: point, id: nil)
    }

    /// The app whose window is at a point ("" if nobody knows).
    private static func owner(of p: CGPoint) -> String {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in list {
            guard let b = (w[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }), b.contains(p), let pid = w[kCGWindowOwnerPID as String] as? pid_t else { continue }
            return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
        }
        return ""
    }

    /// Right after the person agreed, which can take a while: the same thing still has to be there.
    public func recheck(_ t: Target) throws -> Target {
        if let id = t.id { return try target(id: id) }
        guard let p = picture else { throw ToolError("Look at the screen first.") }
        let now = try target(x: (t.point.x - p.origin.x) * p.scale, y: (t.point.y - p.origin.y) * p.scale)
        guard now.label == t.label, now.role == t.role, now.bundleId == t.bundleId else { throw ToolError("The screen changed before that could be clicked. Look again.") }
        return t
    }

    public func click(_ t: Target, double: Bool = false, right: Bool = false) async throws {
        try AX.requireTrust()
        if let id = t.id, let s = seen[id] {
            try await bringForward(s.pid)
            if right, AXUIElementPerformAction(s.element, kAXShowMenuAction as CFString) == .success { return }
            if !double, !right, ["AXButton", "AXLink", "AXMenuItem", "AXCheckBox", "AXPopUpButton", "AXRadioButton", "AXMenuButton"].contains(s.role),
               AXUIElementPerformAction(s.element, kAXPressAction as CFString) == .success { return }
            if AX.get(s.element, kAXFocusedAttribute) != nil, s.role.contains("Text") || s.role.contains("Field") || s.role == "AXComboBox" {
                AXUIElementSetAttributeValue(s.element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            }
        }
        for n in 1...(double ? 2 : 1) {
            for type in right ? [CGEventType.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp] {
                let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: t.point, mouseButton: right ? .right : .left)
                e?.setIntegerValueField(.mouseEventClickState, value: Int64(n))
                e?.post(tap: .cghidEventTap)
                try await Task.sleep(for: .milliseconds(40))
            }
        }
    }

    /// Presses on one thing, moves to another and lets go. The button never stays down.
    public func drag(_ a: Target, to b: Target) async throws {
        try AX.requireTrust()
        if let id = a.id, let s = seen[id] { try await bringForward(s.pid) }
        func post(_ type: CGEventType, _ p: CGPoint) { CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap) }
        post(.mouseMoved, a.point)
        post(.leftMouseDown, a.point)
        var at = a.point
        defer { post(.leftMouseUp, at) }
        try await Task.sleep(for: .milliseconds(120))          // some apps need a moment before it counts as a drag
        let steps = 14
        for i in 1...steps {
            let f = Double(i) / Double(steps)
            at = CGPoint(x: a.point.x + (b.point.x - a.point.x) * f, y: a.point.y + (b.point.y - a.point.y) * f)
            post(.leftMouseDragged, at)
            try await Task.sleep(for: .milliseconds(16))
        }
        try await Task.sleep(for: .milliseconds(120))
    }

    /// Puts the cursor in a field, with everything in it selected if it's to be replaced.
    public func focus(id: Int, replace: Bool) async throws {
        let t = try target(id: id)
        guard let s = seen[id] else { throw ToolError("There's no [\(id)] any more.") }
        try await bringForward(s.pid)
        if AXUIElementSetAttributeValue(s.element, kAXFocusedAttribute as CFString, kCFBooleanTrue) != .success || AX.get(s.element, kAXFocusedAttribute) as? Bool != true { try await click(t) }
        try await Task.sleep(for: .milliseconds(60))
        if replace { try await selectAll() }
    }

    /// Selects everything in the field in use, and makes sure it did: otherwise typing would add to what's there.
    public func selectAll() async throws {
        guard let app = Apps.front(), let f = AX.element(AX.app(app.processIdentifier), kAXFocusedUIElementAttribute) else { throw ToolError("No field is in use. Click one first.") }
        let whole = (AX.text(f, kAXValueAttribute) as NSString).length
        if whole == 0 { return }
        var range = CFRange(location: 0, length: whole)
        if let v = AXValueCreate(.cfRange, &range) { AXUIElementSetAttributeValue(f, kAXSelectedTextRangeAttribute as CFString, v) }
        func selected() -> Int { (AX.text(f, kAXSelectedTextAttribute) as NSString).length }
        if selected() >= whole { return }
        try await press("cmd+a")
        try await Task.sleep(for: .milliseconds(80))
        guard selected() >= whole else { throw ToolError("Couldn't select what's already in that field, so nothing was typed. Select it another way.") }
    }

    // MARK: Menus

    /// The menu bar of an app. With no path: its menus. With one: what's inside, or the item itself.
    private func menuItem(_ path: [String], app: NSRunningApplication) throws -> (item: AXUIElement?, names: [String], inside: [AXUIElement]) {
        guard let bar = AX.element(AX.app(app.processIdentifier), kAXMenuBarAttribute) else { throw ToolError("\(app.localizedName ?? "That app") has no menus.") }
        var level = AX.list(bar, kAXChildrenAttribute), names: [String] = [], item: AXUIElement?
        func plain(_ s: String) -> String { s.lowercased().replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "").trimmingCharacters(in: .whitespaces) }
        for want in path {
            let found = level.first { plain(AX.text($0, kAXTitleAttribute)) == plain(want) }
            guard let found else {
                throw ToolError("There's no “\(want)”\(names.isEmpty ? "" : " in \(names.joined(separator: " > "))"). There is: " + level.map { AX.text($0, kAXTitleAttribute) }.filter { !$0.isEmpty }.prefix(60).joined(separator: ", "))
            }
            item = found; names.append(AX.text(found, kAXTitleAttribute))
            level = AX.list(found, kAXChildrenAttribute).first { AX.text($0, kAXRoleAttribute) == "AXMenu" }.map { AX.list($0, kAXChildrenAttribute) } ?? []
        }
        return (item, names, level)
    }

    /// What choosing this would be: its full path and app, for checking first. Nil path: it only opens more choices, listed in `choices`.
    public func menu(_ path: [String], app name: String?) throws -> (path: [String]?, choices: String, bundleId: String, pid: pid_t, appName: String) {
        try AX.requireTrust()
        guard let app = try name.map(Apps.running) ?? Apps.front() else { throw ToolError("No app is in front.") }
        let id = app.bundleIdentifier ?? ""
        if case .refuse(let why) = ActionGuard.app(id) { throw ToolError(why) }
        let m = try menuItem(path, app: app)
        guard path.isEmpty || !m.inside.isEmpty else {
            guard let i = m.item, AX.get(i, kAXEnabledAttribute) as? Bool != false else { throw ToolError("“\(m.names.joined(separator: " > "))” is greyed out right now.") }
            return (m.names, "", id, app.processIdentifier, app.localizedName ?? "the app")
        }
        let rows = m.inside.compactMap { e -> String? in
            let t = AX.text(e, kAXTitleAttribute)
            guard !t.isEmpty, t != "Apple" else { return nil }
            return t + (AX.get(e, kAXEnabledAttribute) as? Bool == false ? " (greyed out)" : "") + (!path.isEmpty && !AX.list(e, kAXChildrenAttribute).isEmpty ? " >" : "")
        }
        return (nil, "\(app.localizedName ?? "App")\(m.names.map { " > " + $0 }.joined()):\n" + rows.prefix(120).joined(separator: "\n"), id, app.processIdentifier, app.localizedName ?? "the app")
    }

    /// Exactly the item that was checked, in the same app: it may have quit, or another taken its place, meanwhile.
    public func choose(_ path: [String], in pid: pid_t, bundleId: String) async throws {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated, app.bundleIdentifier ?? "" == bundleId else { throw ToolError("That app closed. Nothing was chosen.") }
        try await bringForward(pid)
        let m = try menuItem(path, app: app)
        guard let item = m.item, m.names == path, m.inside.isEmpty else { throw ToolError("That menu changed. Nothing was chosen.") }
        let r = AXUIElementPerformAction(item, kAXPressAction as CFString)
        // A dialog opened by the item can hold up the reply; it did open.
        guard r == .success || r == .cannotComplete else { throw ToolError("\(app.localizedName ?? "The app") didn't accept that.") }
    }

    /// The thing that would get typed text.
    public func focused() -> ActionGuard.Focus {
        guard let app = Apps.front() else { return .init(bundleId: "") }
        let f = AX.element(AX.app(app.processIdentifier), kAXFocusedUIElementAttribute)
        guard let f else { return .init(bundleId: app.bundleIdentifier ?? "") }
        let sub = AX.text(f, kAXSubroleAttribute)
        return .init(role: sub == "AXSecureTextField" ? sub : AX.text(f, kAXRoleAttribute), bundleId: app.bundleIdentifier ?? "")
    }

    public func type(_ text: String) async throws {
        try AX.requireTrust()
        let units = Array(ActionGuard.clean(text).utf16)
        var i = 0
        while i < units.count {
            var n = min(16, units.count - i)
            if n > 1, UTF16.isLeadSurrogate(units[i + n - 1]) { n -= 1 }       // never split an emoji
            let chunk = Array(units[i..<i + n])
            for down in [true, false] {
                let k = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
                k?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                k?.post(tap: .cghidEventTap)
            }
            i += n
            try await Task.sleep(for: .milliseconds(12))
        }
    }

    static let keys: [String: UInt16] = ["return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51, "escape": 53, "esc": 53, "left": 123, "right": 124, "down": 125, "up": 126,
        "home": 115, "end": 119, "pageup": 116, "pagedown": 121, "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15,
        "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35,
        "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47]

    public static func parseKeys(_ s: String) throws -> (UInt16, CGEventFlags) {
        let parts = s.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        var flags: CGEventFlags = []
        for m in parts.dropLast() {
            switch m {
            case "cmd", "command": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "opt", "option", "alt": flags.insert(.maskAlternate)
            case "ctrl", "control": flags.insert(.maskControl)
            default: throw ToolError("Unknown key “\(m)”.")
            }
        }
        guard let last = parts.last, let code = keys[last] else { throw ToolError("Unknown key “\(s)”.") }
        return (code, flags)
    }

    public func press(_ s: String) async throws {
        try AX.requireTrust()
        let (code, flags) = try Self.parseKeys(s)
        for down in [true, false] {
            let k = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
            k?.flags = flags
            k?.post(tap: .cghidEventTap)
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    public func scroll(down: Bool, amount: Int) async throws {
        try AX.requireTrust()
        if let app = Apps.front(), let w = AX.element(AX.app(app.processIdentifier), kAXFocusedWindowAttribute), let f = AX.frame(w) {
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: f.midX, y: f.midY), mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        for _ in 0..<max(1, min(amount, 20)) {
            try Task.checkCancellation()
            CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: down ? -6 : 6, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
            try await Task.sleep(for: .milliseconds(30))
        }
    }
}
