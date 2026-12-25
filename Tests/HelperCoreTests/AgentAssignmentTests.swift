import Foundation
import Testing
import HelperCore
import RemoteCore

@Test func voiceAgentMatchesOnlyExplicitAllowlistedFolderNames() throws {
    let folders = ["/project/Tether", "/project/Noted App"]
    let codex = try #require(AgentAssignment.parse("Ask Codex in tether to run Tests/Unit.swift", folders: folders))
    #expect(codex.backend == .codex)
    #expect(codex.task == "run Tests/Unit.swift")
    #expect(codex.folder == folders[0])
    #expect(codex.confirmation.contains("Tether") && codex.confirmation.contains(codex.task))
    let claude = try #require(AgentAssignment.parse("ask Claude Code in Noted App to review changes.", folders: folders))
    #expect(claude.backend == .claudeCode && claude.folder == folders[1])
    #expect(claude.task == "review changes.")
    #expect(AgentAssignment.parse("Make a note to ask Codex in Tether to run tests", folders: folders) == nil)
    #expect(AgentAssignment.parse("Ask Codex in Tether to ", folders: folders) == nil)
}

@Test func voiceAgentNeverGuessesAmbiguousOrMissingFolders() throws {
    let folders = ["/one/Tether", "/another/TETHER", "/one/Tools"]
    for name in ["Tether", "Teth", "../Tools", "Tools/../Tools", "Unknown"] {
        let assigned = try #require(AgentAssignment.parse("Ask Claude in \(name) to review", folders: folders))
        #expect(assigned.folder == nil)
    }
}
