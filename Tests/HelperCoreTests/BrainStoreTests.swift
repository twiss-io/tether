import Foundation
import Testing
import RemoteCore
@testable import HelperCore

private func store(has tools: Set<String>) -> BrainStore {
    BrainStore(defaults: UserDefaults(suiteName: "brain-\(UUID())")!, service: "io.tethermac.tests.\(UUID())",
               find: { tools.contains($0) ? URL(fileURLWithPath: "/usr/bin/true") : nil }, freefallInstalled: { tools.contains("freefall") })
}

@Test func aNewMacStartsOnABrainItActuallyHas() {
    #expect(store(has: ["codex"]).current == .chatgpt)
    #expect(store(has: ["codex"]).problem == nil)
    #expect(store(has: ["claude", "codex"]).current == .claude)
    #expect(store(has: []).current == .claude)
}

@Test func aChosenBrainStaysChosenEvenIfItStopsWorking() {
    let s = store(has: ["codex"])
    s.current = .claude
    #expect(s.current == .claude)
    #expect(s.problem != nil)
}

@Test func freefallIsOfferedOnceItsInstalled() {
    #expect(!store(has: ["claude"]).available.contains(.freefall))
    #expect(store(has: ["claude", "freefall"]).available == [.claude, .freefall])
}
