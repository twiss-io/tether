import Foundation
import Testing
@testable import RemoteClient

private let office = PairedMac(id: Data([1, 2]), name: "Mac", host: "office.local", port: 47800)
private let home = PairedMac(id: Data([3, 4]), name: "Mac", host: "home.local", port: 47800)

@Test func macSelectionSurvivesRelayUpdatesAndUnpair() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let macs = PairedMacStore(defaults: defaults)
    macs.save(office)
    macs.save(home)
    macs.select(office)
    let t = Date(timeIntervalSince1970: 123)
    macs.seen(office, at: t)
    var changed = office
    changed.relay = "https://example.org"
    macs.save(changed)
    let reopened = PairedMacStore(defaults: defaults)
    #expect(reopened.selected == changed)
    #expect(reopened.lastSeen(office) == t)
    #expect(reopened.lastSeen(home) == nil)
    reopened.remove(changed)
    #expect(reopened.selected == home)
    #expect(reopened.lastSeen(office) == nil)
}

@MainActor @Test func macHistoryFollowsIdentityAndRestoresSelectedChat() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let files = MacHistories(directory: dir)
    let store = ConversationStore()
    let first = store.currentChat
    let id = UUID()
    store.addPending(id: id, text: "Office only", backend: .mac)
    store.fail(id: id, message: "Stopped")
    store.newChat()
    store.addPending(id: UUID(), text: "Later", backend: .mac)
    store.currentChat = first
    try files.save(store, for: office)
    try files.load(store, for: home)
    #expect(store.cards.isEmpty && store.running.isEmpty)
    store.addPending(id: UUID(), text: "Home only", backend: .mac)
    try files.save(store, for: home)
    try files.load(store, for: office)
    #expect(store.currentChat == first)
    #expect(store.messages.map(\.text) == ["Office only"])
    try files.remove(office)
    try files.load(store, for: home)
    #expect(store.messages.map(\.text) == ["Home only"])
}

@MainActor @Test func macHistoryMigrationRequiresAnUnambiguousOwner() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let files = MacHistories(directory: dir)
    let store = ConversationStore()
    let legacy = dir.appendingPathComponent("history.json")
    store.addPending(id: UUID(), text: "Before upgrade", backend: .mac)
    try store.save(to: legacy)
    try files.migrate(legacy, paired: [office, home])
    try files.load(store, for: office)
    #expect(store.cards.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: legacy.path))
    store.addPending(id: UUID(), text: "Before upgrade", backend: .mac)
    try store.save(to: legacy)
    try files.migrate(legacy, paired: [office])
    try files.load(store, for: office)
    #expect(store.messages.map(\.text) == ["Before upgrade"])
    #expect(!FileManager.default.fileExists(atPath: legacy.path))
}

@Test func spokenMacNameMustBeUniqueAndExact() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let macs = PairedMacStore(defaults: defaults)
    macs.save(home)
    #expect(macs.uniqueMatch(" MAC ") == home)
    #expect(macs.uniqueMatch("Mac Pro") == nil)
    #expect(macs.uniqueMatch("Ma") == nil)
    macs.save(office)
    #expect(macs.uniqueMatch("Mac") == nil)
    #expect(macs.uniqueMatch("") == nil)
}

@MainActor @Test func syncRespectsOwnershipAndLocalDeletionAcrossMacSwitches() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let files = MacHistories(directory: dir)
    let mac = ConversationStore(), phone = ConversationStore()
    for (label, owner) in [("local", nil), ("legacy", nil), ("mine", home.id), ("other", office.id)] {
        let id = UUID()
        mac.addPending(id: id, text: label, backend: .mac, from: label == "local" ? nil : "Phone", phoneOwner: owner)
        mac.apply(.answer(id: id, seq: 1, text: "reply", status: .done))
    }
    mac.addPending(id: UUID(), text: "in flight", backend: .mac)
    let turns = mac.history(for: home.id, excluding: [])
    #expect(turns.map(\.text) == ["local", "mine"])
    phone.mergeHistory(turns + turns, from: "Home")
    #expect(phone.cards.count == 2)
    phone.delete(chat: mac.currentChat)
    try files.save(phone, for: home)
    try files.load(phone, for: office)
    phone.mergeHistory(turns, from: "Office")
    #expect(phone.cards.count == 2)
    try files.load(phone, for: home)
    phone.mergeHistory(turns, from: "Home")
    #expect(phone.cards.isEmpty)
}
