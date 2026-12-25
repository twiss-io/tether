import AppKit
import Testing
@testable import MacTools

/// Without these menu items macOS ignores ⌘V and friends, so nobody could paste the relay password.
@MainActor @Test func editingShortcutsAreInTheMenu() {
    let items = AppMenu.make(appName: "Tether").items.flatMap { $0.submenu?.items ?? [] }
    func action(_ key: String, _ flags: NSEvent.ModifierFlags = .command) -> Selector? {
        items.first { $0.keyEquivalent == key && $0.keyEquivalentModifierMask == flags }?.action
    }
    #expect(action("v") == #selector(NSText.paste(_:)))
    #expect(action("c") == #selector(NSText.copy(_:)))
    #expect(action("x") == #selector(NSText.cut(_:)))
    #expect(action("a") == #selector(NSText.selectAll(_:)))
    #expect(action("z") == Selector(("undo:")))
    #expect(action("z", [.command, .shift]) == Selector(("redo:")))
    #expect(action("w") == #selector(NSWindow.performClose(_:)))
    // Sent to whichever text box is in use, not to one fixed object.
    #expect(items.allSatisfy { $0.target == nil })
}
