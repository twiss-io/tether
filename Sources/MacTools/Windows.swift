import AppKit
import ApplicationServices

enum AX {
    static func app(_ pid: pid_t) -> AXUIElement {
        let a = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(a, 1.5)
        return a
    }
    static func get(_ e: AXUIElement, _ k: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, k as CFString, &v) == .success ? v : nil
    }
    static func element(_ e: AXUIElement, _ k: String) -> AXUIElement? {
        guard let v = get(e, k), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }
    static func list(_ e: AXUIElement, _ k: String) -> [AXUIElement] { get(e, k) as? [AXUIElement] ?? [] }
    static func text(_ e: AXUIElement, _ k: String) -> String { get(e, k) as? String ?? "" }
    static func frame(_ e: AXUIElement) -> CGRect? {
        guard let p = get(e, kAXPositionAttribute), let s = get(e, kAXSizeAttribute),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var pt = CGPoint.zero, sz = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &pt), AXValueGetValue(s as! AXValue, .cgSize, &sz) else { return nil }
        return CGRect(origin: pt, size: sz)
    }
    static func set(_ e: AXUIElement, frame f: CGRect) {
        var p = f.origin, s = f.size
        // Position, size, position: some apps clamp a size that doesn't fit where the window is now.
        for _ in 0..<2 {
            if let v = AXValueCreate(.cgPoint, &p) { AXUIElementSetAttributeValue(e, kAXPositionAttribute as CFString, v) }
            if let v = AXValueCreate(.cgSize, &s) { AXUIElementSetAttributeValue(e, kAXSizeAttribute as CFString, v) }
        }
    }
    static func requireTrust() throws {
        guard AXIsProcessTrusted() else { throw ToolError("Tether needs Accessibility. On the Mac, open Tether's Permissions and allow it.") }
    }
    /// A name a person would recognise.
    static func label(_ e: AXUIElement) -> String {
        for k in [kAXTitleAttribute, kAXDescriptionAttribute, "AXLabel", kAXValueAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute] {
            let t = text(e, k).trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { return String(t.prefix(160)).replacingOccurrences(of: "\n", with: " ") }
        }
        return ""
    }
}

public enum Windows {
    /// Where a slot is on a screen. Both rectangles are top-left based, like Accessibility's.
    public static func frame(_ slot: InstantCommand.Slot, in area: CGRect) -> CGRect {
        switch slot {
        case .full: return area
        case .left: return CGRect(x: area.minX, y: area.minY, width: (area.width / 2).rounded(.down), height: area.height)
        case .right:
            let half = (area.width / 2).rounded(.down)
            return CGRect(x: area.minX + half, y: area.minY, width: area.width - half, height: area.height)
        }
    }

    /// Usable areas of every screen, converted from AppKit's bottom-left to top-left coordinates.
    static func areas() -> [CGRect] {
        guard let main = NSScreen.screens.first else { return [] }
        return NSScreen.screens.map { s in
            let v = s.visibleFrame
            return CGRect(x: v.minX, y: main.frame.maxY - v.maxY, width: v.width, height: v.height)
        }
    }

    static func matches(_ actual: CGRect, _ goal: CGRect) -> Bool {
        abs(actual.minX - goal.minX) <= 4 && abs(actual.minY - goal.minY) <= 4 &&
        abs(actual.width - goal.width) <= 4 && abs(actual.height - goal.height) <= 4
    }

    private static func window(_ pid: pid_t) -> AXUIElement? {
        let a = AX.app(pid)
        return AX.element(a, kAXFocusedWindowAttribute) ?? AX.element(a, kAXMainWindowAttribute)
            ?? AX.list(a, kAXWindowsAttribute).first { AX.text($0, kAXSubroleAttribute) == kAXStandardWindowSubrole } ?? AX.list(a, kAXWindowsAttribute).first
    }

    public static func arrange(_ places: [InstantCommand.Placement]) async throws -> String {
        try await arrange(places, recording: nil)
    }

    static func arrange(_ places: [InstantCommand.Placement], recording: WindowChanges?) async throws -> String {
        try AX.requireTrust()
        var screen: CGRect?
        var done: [String] = []
        for p in places {
            try Task.checkCancellation()
            let name = try await Apps.open(p.app)
            var app: NSRunningApplication?, win: AXUIElement?
            for _ in 0..<30 {                       // it may still be starting
                app = try? Apps.running(name)
                win = app.flatMap { window($0.processIdentifier) }
                if win != nil { break }
                try await Task.sleep(for: .milliseconds(200))
            }
            guard let app, let win else { throw ToolError("\(name) has no window to move.") }
            try Task.checkCancellation()
            AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            if AX.get(win, "AXFullScreen") as? Bool == true {
                AXUIElementSetAttributeValue(win, "AXFullScreen" as CFString, kCFBooleanFalse)
                try await Task.sleep(for: .milliseconds(900))
            }
            let all = areas()
            if screen == nil {                      // everything goes on the first window's screen
                let mid = AX.frame(win).map { CGPoint(x: $0.midX, y: $0.midY) }
                screen = all.first { r in mid.map(r.insetBy(dx: -60, dy: -60).contains) ?? false } ?? all.first
            }
            guard let screen else { throw ToolError("There's no screen to arrange windows on.") }
            try Task.checkCancellation()
            let before = AX.frame(win)
            let goal = frame(p.slot, in: screen)
            AX.set(win, frame: goal)
            var verified = false
            for attempt in 0..<5 {
                if attempt > 0 { try await Task.sleep(for: .milliseconds(90)) }
                if let actual = AX.frame(win), matches(actual, goal) { verified = true; break }
            }
            guard verified else {
                let previous = done.isEmpty ? "" : done.joined(separator: " and ") + ". "
                throw ToolError(previous + "Couldn't verify the requested size or position of \(name). The layout may be partly changed.")
            }
            if let before, let after = AX.frame(win), before != after {
                recording?.items.append((win, before, after))
            }
            AXUIElementPerformAction(win, kAXRaiseAction as CFString)
            app.activate()
            done.append(p.slot == .full ? "\(name) fills the screen" : "\(name) is on the \(p.slot.rawValue)")
        }
        return done.joined(separator: " and ") + "."
    }

    public static func list() -> String {
        let front = Apps.front()?.processIdentifier
        let rows = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.map { app -> String in
            let names = AX.list(AX.app(app.processIdentifier), kAXWindowsAttribute).map { AX.text($0, kAXTitleAttribute) }.filter { !$0.isEmpty }
            return "\(app.localizedName ?? "?")\(app.processIdentifier == front ? " (in front)" : "")\(names.isEmpty ? "" : ": " + names.prefix(6).joined(separator: " | "))"
        }
        return rows.joined(separator: "\n")
    }
}
