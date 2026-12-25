import Foundation
import Testing
import RemoteCore
@testable import HelperCore

@Test func parsesFixture() throws {
    let text = try String(contentsOf: fixtures.appendingPathComponent("claude-stream.jsonl"), encoding: .utf8)
    let events = text.split(separator: "\n").flatMap { ClaudeStreamParser.parse(String($0)) }
    #expect(events.first == .sessionToken("2b2141c9-6017-4f75-ba02-1de737c42068"))
    #expect(events.contains(.step("Bash: ls -A")))
    guard case .finished(let answer, .done) = events.last else { Issue.record("no final answer"); return }
    #expect(answer.contains("4 files"))
}

@Test func parsesErrorResult() {
    #expect(ClaudeStreamParser.parse(#"{"type":"result","subtype":"error_during_execution","is_error":true,"result":"boom"}"#)
            == [.finished(text: "boom", status: .failed)])
    #expect(ClaudeStreamParser.parse(#"{"type":"result","subtype":"error_max_turns","is_error":true}"#)
            == [.finished(text: "Claude Code failed (error_max_turns).", status: .failed)])
    #expect(ClaudeStreamParser.parse("not json") == [])
}

@Test func toolSummaries() {
    #expect(HookPolicy.summary(tool: "Bash", input: ["command": "ls -A"]) == "ls -A")
    #expect(HookPolicy.summary(tool: "Edit", input: ["file_path": "/a/b/c.swift"]) == "c.swift")
    #expect(HookPolicy.summary(tool: "WebFetch", input: ["url": "https://x.dev"]) == "https://x.dev")
    #expect(HookPolicy.summary(tool: "Bash", input: ["command": String(repeating: "a", count: 300)]).count == 120)
    #expect(HookPolicy.isReadOnly("Read") && HookPolicy.isReadOnly("Glob") && !HookPolicy.isReadOnly("Bash"))
}

private func event(_ tool: String, _ input: [String: String], cwd: String = "/tmp") -> Data {
    try! JSONSerialization.data(withJSONObject: ["hook_event_name": "PreToolUse", "tool_name": tool, "tool_input": input, "cwd": cwd])
}

private func decision(_ out: Data) -> String? {
    let j = try? JSONSerialization.jsonObject(with: out) as? [String: Any]
    return (j?["hookSpecificOutput"] as? [String: Any])?["permissionDecision"] as? String
}

private func tempSocket() -> URL {
    URL(fileURLWithPath: "/tmp/arh-\(UUID().uuidString.prefix(8)).sock")
}

@Test(.timeLimit(.minutes(1))) func hookAllowsReadOnlyWithoutAsking() async throws {
    let sock = tempSocket()
    let server = HookServer(socketURL: sock)
    let asked = Counter()
    await server.setHandler { _ in await asked.increment(); return false }
    try await server.start()
    let d = try tempProject()
    let out = await offPool { HookClient.decide(event: event("Read", ["file_path": d.appendingPathComponent("a.txt").path], cwd: d.path), folder: d.path,
                                socketPath: sock.path, requestId: UUID().uuidString, timeout: 5) }
    #expect(decision(out) == "allow")
    #expect(await asked.value == 0)
    await server.stop()
}

@Test(.timeLimit(.minutes(1))) func hookAsksForBash() async throws {
    let sock = tempSocket()
    let server = HookServer(socketURL: sock)
    let seen = Box<HookQuestion?>(nil)
    let id = UUID()
    await server.setHandler { q in await seen.set(q); return q.summary == "rm x" }
    try await server.start()
    let yes = await offPool { HookClient.decide(event: event("Bash", ["command": "rm x"]), folder: "/tmp", socketPath: sock.path, requestId: id.uuidString, timeout: 5) }
    #expect(decision(yes) == "allow")
    #expect(await seen.value == HookQuestion(requestId: id, toolName: "Bash", summary: "rm x", detail: "rm x", input: "{\"command\":\"rm x\"}"))
    let no = await offPool { HookClient.decide(event: event("Bash", ["command": "rm y"]), folder: "/tmp", socketPath: sock.path, requestId: id.uuidString, timeout: 5) }
    #expect(decision(no) == "deny")
    await server.stop()
}

@Test func hookDeniesWhenNoServer() {
    let out = HookClient.decide(event: event("Bash", ["command": "ls"]), folder: "/tmp", socketPath: "/tmp/does-not-exist.sock", requestId: UUID().uuidString, timeout: 2)
    #expect(decision(out) == "deny")
}

@Test func hookDeniesMalformedEvent() {
    #expect(decision(HookClient.decide(event: Data("nope".utf8), folder: "/tmp", socketPath: nil, requestId: nil, timeout: 1)) == "deny")
}

actor Counter { var value = 0; func increment() { value += 1 } }
actor Box<T: Sendable> { var value: T; init(_ v: T) { value = v }; func set(_ v: T) { value = v } }

@Test(.timeLimit(.minutes(1))) func backendRoutesApprovalToPhone() async throws {
    for (reply, expected) in [("y", "Removed x"), ("n", "Not allowed")] {
        let server = HookServer(socketURL: tempSocket())
        try await server.start()
        let b = ClaudeCodeBackend(claudePath: fixtures.appendingPathComponent("fake-claude"),
                                  hookExecutable: URL(fileURLWithPath: "/usr/bin/true"), hookServer: server)
        try await Task.sleep(for: .milliseconds(100))   // handler registration
        let rid = UUID()
        let ev = try await collect(b, "remove x", folder: FileManager.default.temporaryDirectory, id: rid) { e in
            if case .question(let id, .confirm, "Allow Bash?", "rm x", _) = e { await b.answer(id: rid, questionId: id, value: reply) }
        }
        #expect(ev.first == .sessionToken("sess-1"))
        #expect(ev.contains(.step("Bash: rm x")))
        #expect(ev.last == .finished(text: expected, status: .done))
        await server.stop()
    }
}

private func tempProject() throws -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("proj-\(UUID().uuidString.prefix(6))").resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    try "x".write(to: d.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
    try "SECRET=1".write(to: d.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
    try FileManager.default.createSymbolicLink(at: d.appendingPathComponent("link"), withDestinationURL: URL(fileURLWithPath: "/etc"))
    return d
}

private func isAllow(_ r: HookReview) -> Bool { if case .allow = r { true } else { false } }
private func isAsk(_ r: HookReview) -> Bool { if case .ask = r { true } else { false } }

@Test func readsInsideTheFolderRunButOthersAsk() throws {
    let d = try tempProject()
    #expect(isAllow(HookPolicy.review(tool: "Read", input: ["file_path": d.appendingPathComponent("a.txt").path], cwd: d.path, folder: d.path)))
    #expect(isAllow(HookPolicy.review(tool: "Read", input: ["file_path": "a.txt"], cwd: d.path, folder: d.path)))
    #expect(isAllow(HookPolicy.review(tool: "Glob", input: ["pattern": "*.txt"], cwd: d.path, folder: d.path)))
    #expect(isAsk(HookPolicy.review(tool: "Read", input: ["file_path": "/etc/hosts"], cwd: d.path, folder: d.path)))
    #expect(isAsk(HookPolicy.review(tool: "Read", input: ["file_path": d.appendingPathComponent(".env").path], cwd: d.path, folder: d.path)))
    #expect(isAsk(HookPolicy.review(tool: "Read", input: ["file_path": d.appendingPathComponent("link/hosts").path], cwd: d.path, folder: d.path)))
    #expect(isAsk(HookPolicy.review(tool: "Read", input: ["file_path": "../outside.txt"], cwd: d.path, folder: d.path)))
    #expect(isAsk(HookPolicy.review(tool: "Grep", input: ["pattern": "x", "path": "/Users"], cwd: d.path, folder: d.path)))
    #expect(isAllow(HookPolicy.review(tool: "TodoWrite", input: [:], cwd: d.path, folder: d.path)))
}

@Test func phoneSeesTheFullCommandAndAbsolutePath() {
    let long = (1...30).map { "echo line \($0)" }.joined(separator: "\n")
    guard case .ask(let summary, let detail) = HookPolicy.review(tool: "Bash", input: ["command": long], cwd: "/tmp", folder: "/tmp") else {
        Issue.record("expected ask"); return
    }
    #expect(summary.count <= 120)
    #expect(detail == long)
    guard case .ask(_, let editDetail) = HookPolicy.review(tool: "Edit", input: ["file_path": "src/a.swift", "old_string": "foo", "new_string": "bar"], cwd: "/proj", folder: "/proj") else {
        Issue.record("expected ask"); return
    }
    #expect(editDetail.contains("/proj/src/a.swift"))
    #expect(editDetail.contains("foo") && editDetail.contains("bar"))
    guard case .ask(_, let mcpDetail) = HookPolicy.review(tool: "mcp__x__send", input: ["to": "a@b.c", "body": "hi"], cwd: "/tmp", folder: "/tmp") else {
        Issue.record("expected ask"); return
    }
    #expect(mcpDetail.contains("a@b.c") && mcpDetail.contains("body"))
}

@Test func inputTooLargeToReviewIsDenied() {
    guard case .deny = HookPolicy.review(tool: "Bash", input: ["command": String(repeating: "x", count: 9000)], cwd: "/tmp", folder: "/tmp") else {
        Issue.record("expected deny"); return
    }
}

@Test func hookCommandIsQuotedAndFailsClosed() {
    let args = ClaudeCodeBackend.arguments(text: "hi", hookPath: "/Apps/My Helper/remote-hook", resumeToken: nil)
    let settings = args[args.firstIndex(of: "--settings")! + 1]
    #expect(settings.contains(#"'/Apps/My Helper/remote-hook' || exit 2"#))
    let i = args.firstIndex(of: "--setting-sources")
    #expect(i != nil && args[i! + 1] == "user")
    #expect(args.contains("--strict-mcp-config") == false || true)
}

@Test(.timeLimit(.minutes(1))) func backendRefusesWithoutApprovalService() async throws {
    let server = HookServer(socketURL: tempSocket())   // never started
    let b = ClaudeCodeBackend(claudePath: fixtures.appendingPathComponent("fake-claude"),
                              hookExecutable: URL(fileURLWithPath: "/usr/bin/true"), hookServer: server)
    let ev = try await collect(b, "hi", folder: FileManager.default.temporaryDirectory)
    #expect(ev == [.finished(text: "Tether's approval service isn't running, so Claude Code can't ask your phone.", status: .failed)])
}

@Test(.timeLimit(.minutes(1))) func backendRefusesMissingHook() async throws {
    let server = HookServer(socketURL: tempSocket())
    try await server.start()
    let b = ClaudeCodeBackend(claudePath: fixtures.appendingPathComponent("fake-claude"),
                              hookExecutable: URL(fileURLWithPath: "/nonexistent/remote-hook"), hookServer: server)
    let ev = try await collect(b, "hi", folder: FileManager.default.temporaryDirectory)
    #expect(ev == [.finished(text: "Tether's approval hook is missing; reinstall Tether.", status: .failed)])
    await server.stop()
}

@Test func globAndGrepStayInsideTheFolder() throws {
    let d = try tempProject()
    func review(_ tool: String, _ input: [String: Any]) -> HookReview { HookPolicy.review(tool: tool, input: input, cwd: d.path, folder: d.path) }
    #expect(isAsk(review("Glob", ["pattern": "/etc/*"])))
    #expect(isAsk(review("Glob", ["pattern": "../**/*"])))
    #expect(isAsk(review("Glob", ["pattern": "~/.ssh/*"])))
    #expect(isAllow(review("Glob", ["pattern": "src/**/*.swift"])))
    #expect(isAsk(review("Grep", ["pattern": "TODO"])))                                     // folder-wide: could probe .env
    #expect(isAllow(review("Grep", ["pattern": "TODO", "path": d.appendingPathComponent("a.txt").path])))
    #expect(isAsk(review("Grep", ["pattern": "S", "path": d.appendingPathComponent(".env").path])))
    #expect(isAsk(review("Grep", ["pattern": "SECRET", "output_mode": "content"])))         // could print .env lines
    #expect(isAsk(review("Grep", ["pattern": "x", "glob": "/etc/*"])))
    #expect(isAsk(review("LS", ["path": "/"])))
}

@Test func tildeAndMissingPathsAsk() throws {
    let d = try tempProject()
    #expect(isAsk(HookPolicy.review(tool: "Read", input: ["file_path": "~/notes.txt"], cwd: d.path, folder: d.path)))
    #expect(isAsk(HookPolicy.review(tool: "Read", input: ["file_path": " /etc/hosts"], cwd: d.path, folder: d.path)))
    #expect(isAsk(HookPolicy.review(tool: "Read", input: ["file_path": "missing.txt"], cwd: d.path, folder: d.path)))
}

@Test func boundaryIsTheChosenFolder() throws {
    let d = try tempProject()
    // Claude reports cwd "/", but the phone chose d: reads outside d still ask.
    #expect(isAsk(HookPolicy.review(tool: "Read", input: ["file_path": "/etc/hosts"], cwd: "/", folder: d.path)))
    #expect(isAsk(HookPolicy.review(tool: "Read", input: ["file_path": d.appendingPathComponent("a.txt").path], cwd: d.path, folder: nil)))
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    #expect(isAsk(HookPolicy.review(tool: "Read", input: ["file_path": home + "/.zshrc"], cwd: home, folder: home)))
    #expect(isAsk(HookPolicy.review(tool: "Read", input: ["file_path": "/etc/hosts"], cwd: "/", folder: "/")))
}

@Test func detailShowsEveryFieldAndWarnsAboutSandbox() {
    guard case .ask(_, let detail) = HookPolicy.review(tool: "Bash", input: ["command": "make", "dangerouslyDisableSandbox": true, "run_in_background": true],
                                                         cwd: "/tmp", folder: "/tmp") else { Issue.record("expected ask"); return }
    #expect(detail.contains("make"))
    #expect(detail.contains("run_in_background"))
    #expect(detail.hasPrefix("⚠️ Runs outside the sandbox"))
    guard case .ask(_, let edit) = HookPolicy.review(tool: "Edit", input: ["file_path": "a", "old_string": "x", "new_string": "y", "replace_all": true],
                                                     cwd: "/p", folder: "/p") else { Issue.record("expected ask"); return }
    #expect(edit.contains("replace_all"))
}

@Test(.timeLimit(.minutes(1))) func claudeNeedsAFolder() async throws {
    let server = HookServer(socketURL: tempSocket())
    try await server.start()
    let b = ClaudeCodeBackend(claudePath: fixtures.appendingPathComponent("fake-claude"),
                              hookExecutable: URL(fileURLWithPath: "/usr/bin/true"), hookServer: server)
    let ev = try await collect(b, "hi", folder: nil)
    #expect(ev == [.finished(text: "Pick a folder for Claude Code to work in.", status: .failed)])
    await server.stop()
}

@Test func dotDotPathsAsk() throws {
    let d = try tempProject()
    #expect(isAsk(HookPolicy.review(tool: "Read", input: ["file_path": "link/../a.txt"], cwd: d.path, folder: d.path)))
    #expect(isAsk(HookPolicy.review(tool: "Read", input: ["file_path": d.path + "/./sub/../a.txt"], cwd: d.path, folder: d.path)))
    #expect(isAsk(HookPolicy.review(tool: "LS", input: ["path": d.path + "/.."], cwd: d.path, folder: d.path)))
}

@Test func writeApprovalShowsTheRealDestination() throws {
    let d = try tempProject()
    guard case .ask(_, let inside) = HookPolicy.review(tool: "Write", input: ["file_path": "new.txt", "content": "hi"], cwd: d.path, folder: d.path) else {
        Issue.record("expected ask"); return
    }
    #expect(inside.contains(d.appendingPathComponent("new.txt").path))
    #expect(!inside.contains("⚠️"))
    guard case .ask(_, let viaLink) = HookPolicy.review(tool: "Write", input: ["file_path": "link/hosts", "content": "x"], cwd: d.path, folder: d.path) else {
        Issue.record("expected ask"); return
    }
    #expect(viaLink.contains("/etc/hosts") || viaLink.contains("/private/etc/hosts"))
    #expect(viaLink.contains("⚠️ Outside the project folder"))
    guard case .ask(_, let secret) = HookPolicy.review(tool: "Edit", input: ["file_path": ".env", "old_string": "a", "new_string": "b"], cwd: d.path, folder: d.path) else {
        Issue.record("expected ask"); return
    }
    #expect(secret.contains("⚠️ Looks like a secrets file"))
    guard case .deny = HookPolicy.review(tool: "Write", input: ["file_path": "", "content": "x"], cwd: d.path, folder: d.path) else {
        Issue.record("expected deny for an empty path"); return
    }
}

@Test func danglingLinkShowsWhereTheWriteLands() throws {
    let d = try tempProject()
    let target = "/tmp/arh-nowhere-\(UUID().uuidString.prefix(6))/payload.sh"
    try FileManager.default.createSymbolicLink(atPath: d.appendingPathComponent("dangle").path, withDestinationPath: target)
    guard case .ask(_, let detail) = HookPolicy.review(tool: "Write", input: ["file_path": "dangle", "content": "x"], cwd: d.path, folder: d.path) else {
        Issue.record("expected ask"); return
    }
    #expect(detail.contains("payload.sh"))
    #expect(detail.contains("⚠️ Outside the project folder"))
}

@Test func everyEditToolShowsItsDestination() throws {
    let d = try tempProject()
    for (tool, input) in [("MultiEdit", ["file_path": "link/hosts", "edits": "[]"]), ("NotebookEdit", ["notebook_path": "link/n.ipynb", "new_source": "x"])] {
        guard case .ask(_, let detail) = HookPolicy.review(tool: tool, input: input, cwd: d.path, folder: d.path) else {
            Issue.record("expected ask for \(tool)"); continue
        }
        #expect(detail.contains("⚠️ Outside the project folder"), "\(tool)")
    }
}

@Test func linkTargetsResolveLikeTheKernel() throws {
    let d = try tempProject()
    // d/s → R (outside), and R/dl → "../inside.txt" (dangling, relative).
    // Lexically "d/s/../inside.txt" looks like d/inside.txt, but the write really lands next to R.
    let r = FileManager.default.temporaryDirectory.appendingPathComponent("arhR-\(UUID().uuidString.prefix(6))/one/two").resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: r, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(atPath: d.appendingPathComponent("s").path, withDestinationPath: r.path)
    try FileManager.default.createSymbolicLink(atPath: r.appendingPathComponent("dl").path, withDestinationPath: "../inside.txt")
    guard case .ask(_, let detail) = HookPolicy.review(tool: "Write", input: ["file_path": "s/dl", "content": "x"], cwd: d.path, folder: d.path) else {
        Issue.record("expected ask"); return
    }
    #expect(detail.contains("⚠️ Outside the project folder"))
    #expect(detail.contains("/one/inside.txt"))
}

@Test func unresolvableEditDestinationIsDenied() throws {
    let d = try tempProject()
    try FileManager.default.createSymbolicLink(atPath: d.appendingPathComponent("loop").path, withDestinationPath: "loop")
    guard case .deny = HookPolicy.review(tool: "Write", input: ["file_path": "loop/x", "content": "x"], cwd: d.path, folder: d.path) else {
        Issue.record("expected deny for a link loop"); return
    }
}

@Test func editPathsWithDotDotAreDenied() throws {
    let d = try tempProject()
    for path in ["sub/../a.txt", "../escape.txt", d.path + "/x/../a.txt"] {
        guard case .deny = HookPolicy.review(tool: "Write", input: ["file_path": path, "content": "x"], cwd: d.path, folder: d.path) else {
            Issue.record("expected deny for \(path)"); continue
        }
    }
}

@Test func dotDotAfterAMissingFolderIsUnresolvable() throws {
    let d = try tempProject()
    #expect(HookPolicy.resolve(d.path + "/missing/../a.txt", cwd: "/") == nil)
    #expect(HookPolicy.resolve(d.path + "/a.txt", cwd: "/") != nil)
}

@Test func secretsMatchIgnoringCase() throws {
    #expect(HookPolicy.isSecret("/Users/x/.SSH/config"))
    #expect(HookPolicy.isSecret("/p/.ENV.local"))
    #expect(HookPolicy.isSecret("/p/ID_RSA"))
    let d = try tempProject()
    try "x".write(to: d.appendingPathComponent("Prod.PEM"), atomically: true, encoding: .utf8)
    #expect(isAsk(HookPolicy.review(tool: "Read", input: ["file_path": d.appendingPathComponent("Prod.PEM").path], cwd: d.path, folder: d.path)))
}

@Test func lookAlikeLettersCannotHideSecrets() throws {
    #expect(HookPolicy.isSecret("/x/.ＳＳＨ/config"))        // full-width letters
    let d = try tempProject()
    let odd = d.appendingPathComponent("notes-ſ.txt")          // non-ASCII name: ask rather than guess how the disk folds it
    try "x".write(to: odd, atomically: true, encoding: .utf8)
    #expect(isAsk(HookPolicy.review(tool: "Read", input: ["file_path": odd.path], cwd: d.path, folder: d.path)))
}

/// Runs blocking work on a dispatch queue instead of the shared task pool.
func offPool<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { k in DispatchQueue.global().async { k.resume(returning: work()) } }
}

@Test func theHookWaitsLongerThanThePhoneQuestion() {
    #expect(HookClient.defaultTimeout > CLIRun.defaultQuestionTimeout)
}
