import Foundation
import Testing
@testable import MacTools

@Test func actionRecoveryExactUndo() {
    let parser = InstantParser(apps: ["Notes"], front: "com.apple.Safari")
    #expect(parser.parse("Undo that!") == .undo)
    #expect(parser.parse("undo the last action") == .undo)
    #expect(parser.parse("undo my whole document") == nil)
    #expect(parser.parse("Make a note saying undo that") == .note("undo that"))
}

@Test func actionRecoveryUndoBelongsToOneOwnerAndExpires() throws {
    let ledger = InstantUndo()
    let mine = Data([1]), other = Data([2])
    let stamp = Date()
    ledger.record(owner: mine, at: stamp) { "Restored." }
    #expect(throws: ToolError.self) { try ledger.restore(owner: other, at: stamp) }
    #expect(try ledger.restore(owner: mine, at: stamp) == "Restored.")
    #expect(throws: ToolError.self) { try ledger.restore(owner: mine, at: stamp) }
    ledger.record(owner: mine, at: stamp) { "Expired." }
    #expect(throws: ToolError.self) { try ledger.restore(owner: mine, at: stamp.addingTimeInterval(610)) }
    ledger.record(owner: mine, at: stamp) { "Stale." }
    ledger.clear()
    #expect(throws: ToolError.self) { try ledger.restore(owner: mine, at: stamp) }
}

@Test func actionRecoverySelectionRespectsPrivacy() {
    #expect(Screen.contextSelection("hello", role: "AXTextField", bundle: "com.apple.Notes") == "hello")
    #expect(Screen.contextSelection("secret", role: "AXSecureTextField", bundle: "com.apple.Notes") == nil)
    #expect(Screen.contextSelection("secret", role: "AXTextField", bundle: "com.apple.Passwords") == nil)
    #expect(Screen.contextSelection("secret", role: "AXTextField", bundle: "") == nil)
    #expect(Screen.contextSelection(String(repeating: "A", count: 8000), role: "AXTextArea", bundle: "com.apple.Notes")?.count == 2000)
}

@Test func actionRecoveryRequiresNewTargetsAfterPause() async throws {
    let screen = Screen()
    try await screen.requireFreshTargets()
    await screen.invalidateTargets()
    await #expect(throws: ToolError.self) { try await screen.requireFreshTargets() }
}
