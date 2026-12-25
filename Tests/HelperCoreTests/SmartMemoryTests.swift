import Foundation
import Testing
@testable import HelperCore

@Test func memoryMigratesAndEditsOlderFacts() throws {
    struct Legacy: Codable { let id: UUID, text: String, added: Date, owner: Data }
    let url = tempFile("legacy")
    let f = Legacy(id: UUID(), text: "My sister is Mei", added: Date(), owner: Data([1]))
    try JSONFile<Legacy>(url: url).save([f])
    let store = MemoryStore(url: url)
    let entry = try #require(store.facts.first)
    #expect(entry.group == .people)
    let updated = try #require(store.edit(entry, text: "  Mei   leads\nTether  ", category: .projects))
    #expect(updated.owner == f.owner && updated.id == f.id && updated.added == f.added)
    #expect(updated.text == "Mei leads Tether")
    #expect(store.edit(entry, text: "stale update", category: .personal) == nil)
    #expect(MemoryStore(url: url).facts.first?.group == .projects)
    #expect(store.briefing.contains("Mei leads Tether") && !store.briefing.contains(f.text))
    store.forget(owner: f.owner)
    #expect(store.facts.isEmpty)
}

@Test func memoryOnlyDeduplicatesWithinOwner() throws {
    let store = MemoryStore(url: tempFile("owners"))
    let local = try #require(store.add("I like tea", category: .preferences))
    store.add("i like tea")
    store.add("I like tea", owner: Data([1]))
    #expect(store.facts.count == 2)
    #expect(store.facts.first?.id == local.id)
    #expect(store.facts.first?.group == .preferences)
    store.forget(owner: Data([1]))
    #expect(store.facts.count == 1)
    let other = try #require(store.add("Another fact"))
    #expect(store.edit(other, text: "I like tea", category: .personal) == nil)
    #expect(store.edit(other, text: " ", category: .personal) == nil)
    #expect(store.edit(other, text: String(repeating: "x", count: 301), category: .personal) == nil)
}

@Test func memoryTemporaryFactsExpireFromPromptAndStorage() throws {
    let url = tempFile("expiry")
    var now = Date()
    let store = MemoryStore(url: url)
    let temp = try #require(store.add("This morning", category: .temporary, now: now))
    let other = try #require(store.add("Always", category: .personal))
    #expect(temp.expires == now.addingTimeInterval(86_400))
    now.addTimeInterval(86_401)
    #expect(store.active(at: now) == [other])
    #expect(!store.briefing.contains("This morning"))
    #expect(JSONFile<MemoryStore.Fact>(url: url).load() == [other])
}

@Test func memoryLocalSpokenAndTypedFactsShareOwnership() throws {
    let store = MemoryStore(url: tempFile("localMemory"))
    let local = try #require(store.add("My project", owner: RequestCoordinator.thisMac))
    let typed = try #require(store.add("My project"))
    #expect(local.id == typed.id)
    #expect(store.facts.count == 1)
    #expect(typed.phoneOwner == nil)
}
