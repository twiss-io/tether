import Foundation
import Testing
import RemoteCore
@testable import RemoteClient

@MainActor @Test func agentDashboardPrioritizesApprovalsAndSeparatesStaleJobs() throws {
    let store = ConversationStore()
    let stale = UUID(), waiting = UUID(), running = UUID(), finished = UUID(), local = UUID()
    store.addPending(id: waiting, text: "Release", backend: .codex, folder: "/work/Tether")
    store.apply(.question(id: waiting, seq: 1, questionId: "q", kind: .confirm, text: "Proceed?", detail: nil, options: []))
    store.addPending(id: running, text: "Build", backend: .claudeCode)
    store.addPending(id: finished, text: "Test", backend: .codex)
    store.apply(.answer(id: finished, seq: 1, text: "17 passed", status: .done))
    store.addPending(id: stale, text: "Old task", backend: .codex)
    store.addPending(id: local, text: "Open Safari", backend: .mac)
    let board = AgentActivity(cards: store.cards, live: [waiting, running, local])
    #expect(board.jobs.map(\.id) == [waiting, running, stale, finished])
    #expect(board.count(.active) == 2)
    #expect(board.count(.approval) == 1)
    #expect(board.count(.completed) == 1)
    #expect(board.count(.issues) == 1)
    #expect(board.filtered(.all, query: "  tether ").map(\.id) == [waiting])
    #expect(board.filtered(.all, query: "17 PASSED").map(\.id) == [finished])
    #expect(board.filtered(.all, query: "claude").map(\.id) == [running])
    #expect(board.filtered(.approval, query: "Build").isEmpty)
}

@MainActor @Test func agentProjectsAndScopedCounts() throws {
    let store = ConversationStore()
    let waiting = UUID(), done = UUID(), failed = UUID()
    store.addPending(id: waiting, text: "Run tests", backend: .codex, folder: "/a/app", from: "Work phone")
    store.apply(.question(id: waiting, seq: 1, questionId: "q", kind: .confirm, text: "Allow build?", detail: nil, options: []))
    store.addPending(id: done, text: "Build", backend: .claudeCode, folder: "/b/app")
    store.apply(.answer(id: done, seq: 1, text: "Done", status: .done))
    store.newChat()
    store.addPending(id: failed, text: "Broken", backend: .codex, folder: "/b/app")
    store.fail(id: failed, message: "Failed")
    let board = store.agentActivity(live: [waiting])
    #expect(board.projects.map(\.title) == ["/a/app", "/b/app"])
    #expect(board.projects.first?.approvals == 1)
    #expect(board.projects.last?.total == 2)
    var scope = AgentActivity.Scope()
    scope.backend = .codex
    scope.folder = "/b/app"
    #expect(board.scoped(scope).jobs.map(\.id) == [failed])
    #expect(board.scoped(scope).count(.active) == 0)
    scope.folder = nil
    scope.query = "work phone"
    #expect(board.scoped(scope).count(.approval) == 1)
    scope.query = ""
    scope.period = .week
    #expect(board.scoped(scope, now: Date().addingTimeInterval(10 * 86400)).jobs.map(\.id) == [waiting])
    store.edit(store.currentChat, .trash, "1")
    #expect(store.agentActivity(live: [waiting]).count(.issues) == 0)
}
