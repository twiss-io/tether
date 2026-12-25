import Foundation
import Testing
import MacTools
import RemoteCore
@testable import HelperCore

struct TrustedActionsTests {
    private let mac = RequestCoordinator.thisMac
    private let phone = Data(repeating: 5, count: 32)

    @Test func actionAllowlistDoesNotIncludeOtherCommands() {
        #expect(InstantCommand.scroll(down: true, pages: 1).trustableAction == .scroll)
        #expect(InstantCommand.volume(.mute).trustableAction == .mute)
        #expect(InstantCommand.media(.pause).trustableAction == .pause)
        #expect(InstantCommand.arrange([.init("Safari", .left)]).trustableAction == nil)
        for command: InstantCommand in [.press("return"), .volume(.unmute), .media(.play), .openApp("Terminal"), .calendar(.today), .note("test"), .undo] {
            #expect(command.trustableAction == nil)
        }
        #expect(TrustableAction(rawValue: "tether.confirm") == nil)
    }

    @Test func scopesPersistExpireAndCanBeRevoked() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = TrustedActions(defaults: defaults)
        let now = Date()
        #expect(!store.allows(.mute, owner: mac, now: now))
        store.remember(.mute, owner: mac, now: now)
        store.remember(.pause, owner: phone, now: now)
        let reopened = TrustedActions(defaults: defaults)
        #expect(reopened.allows(.mute, owner: mac, now: now))
        #expect(!reopened.allows(.mute, owner: phone, now: now))
        #expect(!reopened.allows(.mute, owner: mac, now: now.addingTimeInterval(30 * 86400)))
        let beforeRevoke = reopened.currentRevision
        reopened.revoke(owner: phone)
        reopened.remember(.pause, owner: phone, now: now, ifRevision: beforeRevoke)
        #expect(!reopened.allows(.pause, owner: phone, now: now))
        #expect(reopened.allows(.mute, owner: mac, now: now))
        reopened.revoke(owner: mac, action: .mute)
        #expect(!reopened.allows(.mute, owner: mac, now: now))
    }

    @Test(.timeLimit(.minutes(1))) func trustRequiresNamedChoiceAndNeverExtendsToRoutines() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = TrustedActions(defaults: defaults)
        let inert = URL(fileURLWithPath: "/usr/bin/true")
        let backend = MacBackend(claudePath: inert, codexPath: inert, freefallPath: inert,
            toolsExecutable: inert, hookExecutable: inert, hookServer: HookServer(socketURL: tempFile("no-hook")),
            askFirst: { true }, trustedActions: store, instant: { _ in .volume(.mute) }, perform: { _ in "muted" })
        func attempt(owner: Data?, choice: String, unattended: Bool = false) async throws -> [[String]] {
            var req = AgentRequest(id: UUID(), text: "mute", folder: nil, resumeToken: nil, owner: owner)
            req.unattended = unattended
            var questions: [[String]] = []
            for try await event in backend.run(req) {
                if case .question(let id, .pick, _, _, let options) = event {
                    questions.append(options)
                    await backend.answer(id: req.id, questionId: id, value: choice)
                }
                if case .finished(let result, let status) = event, choice == "1" {
                    #expect(result != "muted")
                    #expect(status == .cancelled)
                }
            }
            return questions
        }
        #expect(try await attempt(owner: mac, choice: "0").count == 1)
        #expect(!store.allows(.mute, owner: mac))
        #expect(try await attempt(owner: mac, choice: "2") == [["Go ahead", "Don't", "Trust mute"]])
        #expect(try await attempt(owner: mac, choice: "0").isEmpty)
        #expect(try await attempt(owner: phone, choice: "1").count == 1)
        #expect(try await attempt(owner: mac, choice: "1", unattended: true) == [["Go ahead", "Don't"]])
        #expect(try await attempt(owner: nil, choice: "1") == [["Go ahead", "Don't"]])
    }

    @Test(.timeLimit(.minutes(1))) func codingConfirmationsRemainExplicit() async throws {
        for kind: Backend in [.claudeCode, .codex] {
            let fake = ScriptedBackend(kind: kind, [.questionThenFinish(id: "danger", allowed: "yes", denied: "no")])
            let file = tempFile("folders")
            defer { try? FileManager.default.removeItem(at: file) }
            let folders = FolderAllowlist(url: file)
            let folder = FileManager.default.temporaryDirectory.path
            try folders.add(folder)
            let c = RequestCoordinator(backends: [kind: fake], screenshots: nil, folders: folders, askFirst: { false })
            let events = Outbox()
            await c.setSink { await events.add($0) }
            let id = UUID()
            try await c.start(id: id, text: "test", backend: kind, folder: folder, owner: mac)
            #expect(await events.waitFor { $0.contains { if case .question = $0 { true } else { false } } })
            await c.answer(id: id, questionId: "danger", value: "n", from: mac)
            #expect(await events.waitFor { $0.contains { if case .answer(_, _, "no", .cancelled) = $0 { true } else { false } } })
        }
    }
}
