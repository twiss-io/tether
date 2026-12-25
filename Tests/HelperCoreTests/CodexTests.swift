import Foundation
import Testing
import RemoteCore
@testable import HelperCore

@Test func codexParsesFixture() throws {
    let text = try String(contentsOf: fixtures.appendingPathComponent("codex-events.jsonl"), encoding: .utf8)
    var p = CodexEventParser()
    let events = text.split(separator: "\n").flatMap { p.parse(String($0)) }
    #expect(events.first == .sessionToken("01a261c2-f2b9-7b22-8d98-37b2aa8942de"))
    #expect(events.contains(.step("Run: ls -la")))
    guard case .finished(let answer, .done) = events.last else { Issue.record("no final answer: \(events)"); return }
    #expect(answer.contains("4 files"))
}

@Test func codexIgnoresUnknownEvents() {
    var p = CodexEventParser()
    #expect(p.parse(#"{"type":"something.new","x":1}"#) == [])
    #expect(p.parse("not json") == [])
}

@Test func codexFailedTurnIsFailed() {
    var p = CodexEventParser()
    #expect(p.parse(#"{"type":"turn.failed","error":{"message":"rate limited"}}"#) == [.finished(text: "rate limited", status: .failed)])
    var q = CodexEventParser()
    #expect(q.parse(#"{"type":"error","message":"boom"}"#) == [.finished(text: "boom", status: .failed)])
}

@Test func codexFileChangeIsAStep() {
    var p = CodexEventParser()
    let line = #"{"type":"item.completed","item":{"id":"i","type":"file_change","changes":[{"path":"/a/b/main.swift","kind":"update"}]}}"#
    #expect(p.parse(line) == [.step("Edit: main.swift")])
}

@Test func promptCannotBecomeAFlag() {
    let evil = "--dangerously-bypass-approvals-and-sandbox"
    let folder = URL(fileURLWithPath: "/tmp/p")
    for args in [CodexBackend.arguments(text: evil, folder: folder, resumeToken: nil),
                 CodexBackend.arguments(text: evil, folder: folder, resumeToken: "abc"),
                 ClaudeCodeBackend.arguments(text: evil, hookPath: "/h", resumeToken: nil),
                 ClaudeCodeBackend.arguments(text: evil, hookPath: "/h", resumeToken: "abc")] {
        let dash = args.firstIndex(of: "--")
        #expect(dash != nil)
        #expect(args.last == evil)
        #expect(args.firstIndex(of: evil)! > dash!)
        #expect(!args.contains("--dangerously-skip-permissions"))
    }
    #expect(CodexBackend.arguments(text: "hi", folder: folder, resumeToken: nil).contains("workspace-write"))
}

@Test(.timeLimit(.minutes(1))) func codexBackendRunsFake() async throws {
    let b = CodexBackend(codexPath: fixtures.appendingPathComponent("fake-codex"))
    let ev = try await collect(b, "anything", folder: FileManager.default.temporaryDirectory)
    #expect(ev.first == .sessionToken("t-1"))
    #expect(ev.last == .finished(text: "All done", status: .done))
}

@Test func codexResumeTokenMustLookLikeAnId() {
    #expect(CodexBackend.arguments(text: "hi", folder: URL(fileURLWithPath: "/tmp"), resumeToken: "--evil").contains("resume") == false)
}
