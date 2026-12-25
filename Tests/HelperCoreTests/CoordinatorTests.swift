import Foundation
import Testing
import RemoteCore
@testable import HelperCore

private func coordinator(_ backends: [any AgentBackend], folders: FolderAllowlist? = nil) async -> (RequestCoordinator, Outbox) {
    let out = Outbox()
    let c = RequestCoordinator(backends: Dictionary(uniqueKeysWithValues: backends.map { ($0.kind, $0) }),
                               screenshots: FakeScreenshots(), folders: folders ?? FolderAllowlist(url: tempFile("folders")))
    await c.setSink { await out.add($0) }
    return (c, out)
}

@Test(.timeLimit(.minutes(1))) func seqIsMonotonicAndScreenshotFollows() async throws {
    let b = ScriptedBackend([.event(.step("one")), .event(.step("two")), .event(.finished(text: "Done", status: .done))])
    let (c, out) = await coordinator([b])
    let id = UUID()
    try await c.start(id: id, text: "go", backend: .mac, folder: nil)
    #expect(await out.waitFor { $0.contains { if case .screenshot = $0 { true } else { false } } })
    let msgs = await out.messages.filter { $0.seq != nil }
    #expect(msgs.map(\.seq) == [1, 2, 3, 4])
    #expect(msgs[2] == .answer(id: id, seq: 3, text: "Done", status: .done))
    #expect(msgs[3] == .screenshot(id: id, seq: 4, jpeg: Data([0xFF, 0xD8, 0xFF])))
    var idle = false
    for _ in 0..<100 { if await c.busyRequestId == nil { idle = true; break }; try await Task.sleep(for: .milliseconds(20)) }
    #expect(idle)
}

@Test(.timeLimit(.minutes(1))) func secondAskWhileBusyFails() async throws {
    let b = ScriptedBackend([.wait, .event(.finished(text: "Done", status: .done))])
    let (c, _) = await coordinator([b])
    try await c.start(id: UUID(), text: "a", backend: .mac, folder: nil)
    await #expect(throws: CoordinatorError.busy) { try await c.start(id: UUID(), text: "b", backend: .mac, folder: nil) }
    b.release()
}

@Test(.timeLimit(.minutes(1))) func replaySendsOnlyNewer() async throws {
    let b = ScriptedBackend([.event(.step("one")), .event(.step("two")), .event(.step("three")), .wait, .event(.finished(text: "Done", status: .done))])
    let (c, out) = await coordinator([b])
    let id = UUID()
    try await c.start(id: id, text: "go", backend: .mac, folder: nil)
    #expect(await out.waitFor { $0.count >= 3 })
    let before = await out.messages.count
    await c.replay(id: id, afterSeq: 1)
    #expect(await out.waitFor { $0.count == before + 2 })
    let replayed = await Array(out.messages.suffix(2))
    #expect(replayed == [.step(id: id, seq: 2, text: "two"), .step(id: id, seq: 3, text: "three")])
    b.release()
}

@Test(.timeLimit(.minutes(1))) func questionTimeoutClosesQuestionAndReplayShowsIt() async throws {
    let b = ScriptedBackend([.event(.question(id: "q", kind: .confirm, text: "Allow?", detail: nil, options: [])),
                             .event(.questionClosed(id: "q", outcome: "No answer in time")),
                             .event(.finished(text: "The user said no.", status: .cancelled))])
    let (c, out) = await coordinator([b])
    let id = UUID()
    try await c.start(id: id, text: "go", backend: .mac, folder: nil)
    #expect(await out.waitFor { $0.contains { if case .screenshot = $0 { true } else { false } } })
    let before = await out.messages.count
    await c.replay(id: id, afterSeq: 0)
    #expect(await out.waitFor { $0.count >= before + 4 })
    let replayed = await Array(out.messages.dropFirst(before))
    #expect(replayed.contains(.questionClosed(id: id, seq: 2, questionId: "q", outcome: "No answer in time")))
}

@Test(.timeLimit(.minutes(1))) func answersReachTheBackend() async throws {
    let b = ScriptedBackend([.questionThenFinish(id: "q", allowed: "Moved", denied: "Kept")])
    let (c, out) = await coordinator([b])
    let id = UUID()
    try await c.start(id: id, text: "go", backend: .mac, folder: nil)
    #expect(await out.waitFor { $0.contains { if case .question = $0 { true } else { false } } })
    await c.answer(id: UUID(), questionId: "q", value: "y")   // wrong request id: ignored
    await c.answer(id: id, questionId: "q", value: "y")
    #expect(await out.waitFor { $0.contains(.answer(id: id, seq: 3, text: "Moved", status: .done)) })
}

@Test(.timeLimit(.minutes(1))) func codingBackendNeedsAllowedFolder() async throws {
    let folders = FolderAllowlist(url: tempFile("folders"))
    let allowed = FileManager.default.temporaryDirectory.path
    try folders.add(allowed)
    let b = ScriptedBackend(kind: .claudeCode, [.event(.finished(text: "ok", status: .done))])
    let (c, _) = await coordinator([b], folders: folders)
    await #expect(throws: CoordinatorError.folderNotAllowed) { try await c.start(id: UUID(), text: "x", backend: .claudeCode, folder: "/etc") }
    await #expect(throws: CoordinatorError.folderNotAllowed) { try await c.start(id: UUID(), text: "x", backend: .claudeCode, folder: nil) }
    await #expect(throws: CoordinatorError.folderNotAllowed) { try await c.start(id: UUID(), text: "x", backend: .claudeCode, folder: allowed + "/../../etc") }
    try await c.start(id: UUID(), text: "x", backend: .claudeCode, folder: allowed)
    #expect(b.lastRequest?.folder?.path == URL(fileURLWithPath: allowed).resolvingSymlinksInPath().path)
    await #expect(throws: CoordinatorError.unknownBackend) { try await c.start(id: UUID(), text: "x", backend: .codex, folder: allowed) }
}

@Test(.timeLimit(.minutes(1))) func followUpContinuesTheSameSession() async throws {
    let folders = FolderAllowlist(url: tempFile("folders"))
    let dir = FileManager.default.temporaryDirectory.path
    try folders.add(dir)
    let b = ScriptedBackend(kind: .claudeCode, [.event(.sessionToken("s1")), .event(.finished(text: "ok", status: .done))])
    let (c, out) = await coordinator([b], folders: folders)
    try await c.start(id: UUID(), text: "first", backend: .claudeCode, folder: dir)
    #expect(await out.waitFor { $0.contains { if case .screenshot = $0 { true } else { false } } })
    #expect(b.lastRequest?.resumeToken == nil)
    try await c.start(id: UUID(), text: "second", backend: .claudeCode, folder: dir)
    #expect(b.lastRequest?.resumeToken == "s1")
}

@Test func storesPersist() throws {
    let url = tempFile("devices")
    let s = PairedDeviceStore(url: url)
    let d = PairedDevice(name: "Phone", publicKey: Data([1, 2, 3]), pairedAt: Date(timeIntervalSince1970: 0))
    try s.add(d)
    #expect(PairedDeviceStore(url: url).contains(publicKey: Data([1, 2, 3])))
    try s.remove(publicKey: Data([1, 2, 3]))
    #expect(!PairedDeviceStore(url: url).contains(publicKey: Data([1, 2, 3])))
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("allow-\(UUID().uuidString.prefix(6))")
    try FileManager.default.createDirectory(at: base.appendingPathComponent("b"), withIntermediateDirectories: true)
    let f = FolderAllowlist(url: tempFile("folders"))
    try f.add(base.path + "/a/../b")
    let canonical = base.appendingPathComponent("b").resolvingSymlinksInPath().path
    #expect(f.paths == [canonical])
    #expect(f.match(base.appendingPathComponent("b").path) == canonical)
    #expect(f.match(canonical) == canonical)
    #expect(f.match(base.path) == nil)
}

@Test func swappedFolderIsNoLongerAllowed() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("swap-\(UUID().uuidString.prefix(6))").resolvingSymlinksInPath()
    let proj = base.appendingPathComponent("proj")
    try FileManager.default.createDirectory(at: proj, withIntermediateDirectories: true)
    let f = FolderAllowlist(url: tempFile("folders"))
    try f.add(proj.path)
    #expect(f.match(proj.path) == proj.path)
    // Someone replaces the allowed folder with a symlink to somewhere else.
    try FileManager.default.removeItem(at: proj)
    try FileManager.default.createSymbolicLink(at: proj, withDestinationURL: URL(fileURLWithPath: "/etc"))
    #expect(f.match(proj.path) == nil)
}

@Test func addingAMissingFolderFails() {
    let f = FolderAllowlist(url: tempFile("folders"))
    #expect(throws: (any Error).self) { try f.add("/definitely/not/here") }
}

@Test(.timeLimit(.minutes(1))) func onlyTheOwnerCanTouchARequest() async throws {
    let b = ScriptedBackend([.questionThenFinish(id: "q", allowed: "Moved", denied: "Kept")])
    let (c, out) = await coordinator([b])
    let id = UUID(), owner = Data([1]), other = Data([2])
    try await c.start(id: id, text: "go", backend: .mac, folder: nil, owner: owner)
    #expect(await out.waitFor { $0.contains { if case .question = $0 { true } else { false } } })
    await c.answer(id: id, questionId: "q", value: "y", from: other)          // ignored
    let before = await out.messages.count
    await c.replay(id: id, afterSeq: 0, for: other)                          // nothing
    try await Task.sleep(for: .milliseconds(100))
    #expect(await out.messages.count == before)
    await c.answer(id: id, questionId: "q", value: "n", from: owner)
    #expect(await out.waitFor { $0.contains(.answer(id: id, seq: 3, text: "Kept", status: .cancelled)) })
}

@Test(.timeLimit(.minutes(1))) func revokingCancelsTheRequestAndForgetsIt() async throws {
    let b = ScriptedBackend([.event(.step("one")), .wait, .event(.finished(text: "late", status: .done))])
    let (c, out) = await coordinator([b])
    let id = UUID(), owner = Data([9])
    try await c.start(id: id, text: "go", backend: .mac, folder: nil, owner: owner)
    #expect(await out.waitFor { $0.contains(.step(id: id, seq: 1, text: "one")) })
    await c.revoke(owner: owner)
    #expect(await out.waitFor { $0.contains { if case .answer(_, _, "Cancelled", .cancelled) = $0 { true } else { false } } })
    let before = await out.messages.count
    await c.replay(id: id, afterSeq: 0, for: owner)
    try await Task.sleep(for: .milliseconds(100))
    #expect(await out.messages.count == before)
}

@Test(.timeLimit(.minutes(1))) func conversationsAreNotSharedBetweenPhones() async throws {
    let folders = FolderAllowlist(url: tempFile("folders"))
    let dir = FileManager.default.temporaryDirectory.path
    try folders.add(dir)
    let b = ScriptedBackend(kind: .claudeCode, [.event(.sessionToken("secret-session")), .event(.finished(text: "ok", status: .done))])
    let (c, out) = await coordinator([b], folders: folders)
    try await c.start(id: UUID(), text: "a", backend: .claudeCode, folder: dir, owner: Data([1]))
    #expect(await out.waitFor { $0.contains { if case .screenshot = $0 { true } else { false } } })
    try await c.start(id: UUID(), text: "b", backend: .claudeCode, folder: dir, owner: Data([2]))
    #expect(b.lastRequest?.resumeToken == nil)                  // another phone doesn't get phone 1's session
}

@Test(.timeLimit(.minutes(1))) func revokingForgetsConversations() async throws {
    let folders = FolderAllowlist(url: tempFile("folders"))
    let dir = FileManager.default.temporaryDirectory.path
    try folders.add(dir)
    let b = ScriptedBackend(kind: .claudeCode, [.event(.sessionToken("s1")), .event(.finished(text: "ok", status: .done))])
    let (c, out) = await coordinator([b], folders: folders)
    try await c.start(id: UUID(), text: "a", backend: .claudeCode, folder: dir, owner: Data([1]))
    #expect(await out.waitFor { $0.contains { if case .screenshot = $0 { true } else { false } } })
    await c.revoke(owner: Data([1]))
    try await c.start(id: UUID(), text: "b", backend: .claudeCode, folder: dir, owner: Data([1]))
    #expect(b.lastRequest?.resumeToken == nil)
}

@Test(.timeLimit(.minutes(1))) func resumingARequestTheMacLostEndsTheCard() async throws {
    let (c, out) = await coordinator([ScriptedBackend([])])
    let id = UUID()
    await c.replay(id: id, afterSeq: 4, for: Data([1]))
    #expect(await out.waitFor { $0.contains(.answer(id: id, seq: 5, text: "Your Mac restarted, so this request was lost.", status: .failed)) })
}

@Test(.timeLimit(.minutes(1))) func hugeResumeNumbersCannotCrash() async throws {
    let (c, out) = await coordinator([ScriptedBackend([])])
    await c.replay(id: UUID(), afterSeq: Int.max, for: Data([1]))
    await c.replay(id: UUID(), afterSeq: -5, for: Data([1]))
    try await Task.sleep(for: .milliseconds(100))
    #expect(await out.messages.isEmpty)
}

@Test(.timeLimit(.minutes(1))) func eachChatContinuesItsOwnSession() async throws {
    let folders = FolderAllowlist(url: tempFile("folders"))
    let dir = FileManager.default.temporaryDirectory.path
    try folders.add(dir)
    let b = ScriptedBackend(kind: .claudeCode, [.event(.sessionToken("s1")), .event(.finished(text: "ok", status: .done))])
    let (c, _) = await coordinator([b], folders: folders)
    let one = UUID(), two = UUID()
    func ask(_ chat: UUID) async throws -> String? {
        try await c.start(id: UUID(), text: "x", backend: .claudeCode, folder: dir, chat: chat)
        for _ in 0..<100 where await c.busyRequestId != nil { try await Task.sleep(for: .milliseconds(20)) }
        return b.lastRequest?.resumeToken
    }
    #expect(try await ask(one) == nil)
    #expect(try await ask(two) == nil)      // a new chat starts fresh
    #expect(try await ask(one) == "s1")     // going back continues
}

private func bypassing(_ b: any AgentBackend, ask: Bool = false) async -> (RequestCoordinator, Outbox) {
    let out = Outbox()
    let c = RequestCoordinator(backends: [b.kind: b], screenshots: nil, folders: FolderAllowlist(url: tempFile("folders")), askFirst: { ask })
    await c.setSink { await out.add($0) }
    return (c, out)
}

@Test(.timeLimit(.minutes(1))) func withoutAskFirstActionsGoAheadAndAreRecorded() async throws {
    let (c, out) = await bypassing(ScriptedBackend([.questionThenFinish(id: "q", allowed: "Moved", denied: "No")]))
    try await c.start(id: UUID(), text: "x", backend: .mac, folder: nil)
    #expect(await out.waitFor { $0.contains { if case .answer(_, _, "Moved", .done) = $0 { true } else { false } } })
    let sent = await out.messages
    #expect(sent.contains { if case .step(_, _, "Allowed automatically: rm x") = $0 { true } else { false } })
    #expect(!sent.contains { switch $0 { case .question, .questionClosed: true; default: false } })
}

@Test(.timeLimit(.minutes(1))) func aQuestionThatKeepsRepeatingReachesThePhone() async throws {
    let q = ScriptedBackend.Step.event(.question(id: "r", kind: .confirm, text: "Try again?", detail: nil, options: []))
    let (c, out) = await bypassing(ScriptedBackend([q, q, q, q, .wait]))
    try await c.start(id: UUID(), text: "x", backend: .mac, folder: nil)
    #expect(await out.waitFor { $0.contains { if case .question = $0 { true } else { false } } })
}

@Test(.timeLimit(.minutes(1))) func choicesAreAlwaysYours() async throws {
    let (c, out) = await bypassing(ScriptedBackend([.event(.question(id: "p", kind: .pick, text: "Which?", detail: nil, options: ["a", "b"])), .wait]))
    try await c.start(id: UUID(), text: "x", backend: .mac, folder: nil)
    #expect(await out.waitFor { $0.contains { if case .question(_, _, _, .pick, _, _, _) = $0 { true } else { false } } })
}

@Test(.timeLimit(.minutes(1))) func askFirstStillAsks() async throws {
    let (c, out) = await bypassing(ScriptedBackend([.questionThenFinish(id: "q", allowed: "Moved", denied: "No")]), ask: true)
    try await c.start(id: UUID(), text: "x", backend: .mac, folder: nil)
    #expect(await out.waitFor { $0.contains { if case .question = $0 { true } else { false } } })
}

/// Takes its time, like a real screenshot.
private struct SlowScreenshots: Screenshotting {
    func captureMainDisplayJPEG(width: Int, quality: Double) async throws -> Data { try await Task.sleep(for: .milliseconds(800)); return Data([0xFF, 0xD8, 0xFF]) }
}

@Test(.timeLimit(.minutes(1))) func theNextRequestCanStartAsSoonAsTheAnswerIsIn() async throws {
    let a = ScriptedBackend([.event(.finished(text: "Done", status: .done))])
    let out = Outbox()
    let c = RequestCoordinator(backends: [.mac: a], screenshots: SlowScreenshots(), folders: FolderAllowlist(url: tempFile("folders")))
    await c.setSink { await out.add($0) }
    let first = UUID()
    try await c.start(id: first, text: "one", backend: .mac, folder: nil)
    #expect(await out.waitFor { $0.contains { if case .answer(first, _, _, _) = $0 { true } else { false } } })
    try await c.start(id: UUID(), text: "two", backend: .mac, folder: nil)        // the screenshot of the first is still being taken
    #expect(await out.waitFor { $0.contains { if case .screenshot(first, _, _) = $0 { true } else { false } } })   // and still arrives
}

@Test func escapeTwiceQuicklyStops() {
    var d = DoublePress()
    let presses = [0, 0.6, 0.9, 2.5, 3.0].map { d.press(at: $0) }
    #expect(presses == [false, true, false, false, true])     // the second within a second; then counting starts again
}

@Test(.timeLimit(.minutes(1))) func stoppingTheMacLeavesCodingJobsRunning() async throws {
    let mac = ScriptedBackend(kind: .mac, [.wait, .event(.finished(text: "Done", status: .done))])
    let code = ScriptedBackend(kind: .claudeCode, [.wait, .event(.finished(text: "Done", status: .done))])
    let folders = FolderAllowlist(url: tempFile("folders"))
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("proj-\(UUID())")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try folders.add(dir.path)
    let (c, _) = await coordinator([mac, code], folders: folders)
    let a = UUID(), b = UUID()
    try await c.start(id: a, text: "tidy", backend: .mac, folder: nil)
    try await c.start(id: b, text: "fix tests", backend: .claudeCode, folder: dir.path)
    #expect(await c.stopMac() == [a])
    #expect(mac.cancelled.contains(a) && !code.cancelled.contains(b))
}

@Test(.timeLimit(.minutes(1))) func stoppingTheMacNeverLeavesItBusy() async throws {
    let mac = ScriptedBackend(kind: .mac, [.wait, .event(.finished(text: "Done", status: .done))])
    let (c, _) = await coordinator([mac])
    try await c.start(id: UUID(), text: "tidy", backend: .mac, folder: nil)
    _ = await c.stopMac()
    var free = false
    for _ in 0..<100 { if await c.busyRequestId == nil { free = true; break }; try await Task.sleep(for: .milliseconds(20)) }
    #expect(free)
    try await c.start(id: UUID(), text: "next", backend: .mac, folder: nil)        // not "still doing your last request"
}

@Test func privateModeBlocksRequestsUntilExplicitlyResumed() async throws {
    let (c, out) = await coordinator([ScriptedBackend([.event(.finished(text: "Done", status: .done))])])
    await c.setPrivate(true)
    await #expect(throws: CoordinatorError.privateMode) {
        try await c.start(id: UUID(), text: "Open Notes", backend: .mac, folder: nil)
    }
    #expect(await out.messages.isEmpty)
    await c.setPrivate(false)
    try await c.start(id: UUID(), text: "Open Notes", backend: .mac, folder: nil)
    #expect(await out.waitFor { !$0.isEmpty })
}

@Test func voiceObserverCanStartTheNextTaskAtCompletion() async throws {
    let backend = ScriptedBackend([.event(.finished(text: "Done", status: .done))])
    let (c, out) = await coordinator([backend])
    let first = UUID(), next = UUID()
    await c.setObserver { [weak c] event in
        if case .message(.answer(let id, _, _, _)) = event, id == first {
            do { try await c?.start(id: next, text: "second", backend: .mac, folder: nil) }
            catch { Issue.record("Queue could not advance: \(error)") }
        }
    }
    try await c.start(id: first, text: "first", backend: .mac, folder: nil)
    #expect(await out.waitFor { $0.contains(.answer(id: next, seq: 1, text: "Done", status: .done)) })
}

@Test func cancelDuringStartupTerminatesBeforeAgentRuns() async throws {
    let backend = ScriptedBackend([.event(.finished(text: "unexpected", status: .done))])
    let (c, out) = await coordinator([backend])
    let id = UUID()
    await c.setObserver { [weak c] event in
        if case .started = event { await c?.cancel(id: id) }
    }
    try await c.start(id: id, text: "cancel", backend: .mac, folder: nil)
    #expect(await out.waitFor { $0.contains { if case .answer(_, _, _, .cancelled) = $0 { true } else { false } } })
    #expect(await c.busyRequestId == nil)
}

@Test func handoffUsesTextInsteadOfAnOldAgentToken() async throws {
    let b = ScriptedBackend([.event(.sessionToken("phone-only")), .event(.finished(text: "Ready", status: .done))])
    let (c, out) = await coordinator([b])
    let phone = Data([9]), chat = UUID(), first = UUID()
    try await c.start(id: first, text: "First", backend: .mac, folder: nil, owner: phone, chat: chat)
    #expect(await out.waitFor { $0.contains(.answer(id: first, seq: 1, text: "Ready", status: .done)) })
    await c.setHandoff { owner, thread in owner == phone && thread == chat ? "Earlier Mac turn" : nil }
    try await c.start(id: UUID(), text: "Continue", backend: .mac, folder: nil, owner: phone, chat: chat)
    #expect(b.lastRequest?.handoffContext == "Earlier Mac turn")
    #expect(b.lastRequest?.owner == phone)
    #expect(b.lastRequest?.resumeToken == nil)
}
