import Foundation
import CoreGraphics
import RemoteCore

/// Posts mouse and keyboard events (needs Accessibility permission for the helper).
public actor InputInjector: InputInjecting {
    private var buttonDown: ButtonKind?
    private var keysDown: Set<UInt16> = []
    public static let maxTextLength = 2000

    public init() {}

    private var cursor: CGPoint { CGEvent(source: nil)?.location ?? .zero }

    private func post(_ e: CGEvent?) { e?.post(tap: .cghidEventTap) }

    private func mouse(_ type: CGEventType, at p: CGPoint, button: CGMouseButton, clickState: Int64 = 1) {
        let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: button)
        e?.setIntegerValueField(.mouseEventClickState, value: clickState)
        post(e)
    }

    private func moveEvent(to p: CGPoint) {
        switch buttonDown {
        case .left?: mouse(.leftMouseDragged, at: p, button: .left)
        case .right?: mouse(.rightMouseDragged, at: p, button: .right)
        case nil: mouse(.mouseMoved, at: p, button: .left)
        }
    }

    public func inject(_ e: InputEvent, display: DisplayInfo) async {
        switch e {
        case .moveTo(let x, let y):
            moveEvent(to: DisplayMapper.globalPoint(normalizedX: x, normalizedY: y, display: display))
        case .moveBy(let dx, let dy):
            moveEvent(to: DisplayMapper.moved(from: cursor, dx: dx, dy: dy, display: display))
        case .button(let kind, let down):
            let p = cursor
            switch (kind, down) {
            case (.left, true): mouse(.leftMouseDown, at: p, button: .left); buttonDown = .left
            case (.left, false): mouse(.leftMouseUp, at: p, button: .left); buttonDown = nil
            case (.right, true): mouse(.rightMouseDown, at: p, button: .right); buttonDown = .right
            case (.right, false): mouse(.rightMouseUp, at: p, button: .right); buttonDown = nil
            }
        case .click(let kind, let count):
            let p = cursor
            for n in 1...max(1, min(count, 3)) {
                if kind == .left {
                    mouse(.leftMouseDown, at: p, button: .left, clickState: Int64(n)); mouse(.leftMouseUp, at: p, button: .left, clickState: Int64(n))
                } else {
                    mouse(.rightMouseDown, at: p, button: .right, clickState: Int64(n)); mouse(.rightMouseUp, at: p, button: .right, clickState: Int64(n))
                }
            }
        case .scroll(let dx, let dy):
            post(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                         wheel1: Self.wheelDelta(dy), wheel2: Self.wheelDelta(dx), wheel3: 0))
        case .key(let code, let modifiers, let down):
            if down { keysDown.insert(code) } else { keysDown.remove(code) }
            let k = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
            k?.flags = Self.flags(modifiers)
            post(k)
        case .text(let s):
            let units = Array(String(s.prefix(Self.maxTextLength)).utf16)
            var i = 0
            while i < units.count {
                let chunk = Array(units[i..<min(i + 16, units.count)])
                for down in [true, false] {
                    let k = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
                    k?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                    post(k)
                }
                i += 16
            }
        }
    }

    public func releaseAll() async {
        let p = cursor
        switch buttonDown {
        case .left?: mouse(.leftMouseUp, at: p, button: .left)
        case .right?: mouse(.rightMouseUp, at: p, button: .right)
        case nil: break
        }
        buttonDown = nil
        for code in keysDown { post(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)) }
        keysDown = []
    }

    /// Clamped while still a Double: converting a huge or non-finite value to an integer would crash.
    public static func wheelDelta(_ d: Double) -> Int32 {
        guard d.isFinite else { return 0 }
        return Int32(min(max(d, -10_000), 10_000))
    }

    static func flags(_ m: KeyModifiers) -> CGEventFlags {
        var f: CGEventFlags = []
        if m.contains(.command) { f.insert(.maskCommand) }
        if m.contains(.option) { f.insert(.maskAlternate) }
        if m.contains(.control) { f.insert(.maskControl) }
        if m.contains(.shift) { f.insert(.maskShift) }
        return f
    }
}
