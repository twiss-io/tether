import Foundation
import RemoteCore
@testable import HelperCore

/// A backend that plays a script. `.question` steps wait for an answer; `.wait` pauses until `release()`.
final class ScriptedBackend: AgentBackend, @unchecked Sendable {
    enum Step: Sendable { case event(AgentEvent), questionThenFinish(id: String, allowed: String, denied: String), wait }
    let kind: Backend
    private let script: [Step]
    private let lock = NSLock()
    private var answers: [String: CheckedContinuation<String, Never>] = [:]
    private var gate: CheckedContinuation<Void, Never>?
    private var cont: AsyncThrowingStream<AgentEvent, Error>.Continuation?
    var lastRequest: AgentRequest? { lock.withLock { _last } }
    private var _last: AgentRequest?

    init(kind: Backend = .mac, _ script: [Step]) { self.kind = kind; self.script = script }

    func isAvailable() async -> Bool { true }

    func run(_ request: AgentRequest) -> AsyncThrowingStream<AgentEvent, Error> {
        let (stream, c) = AsyncThrowingStream.makeStream(of: AgentEvent.self)
        lock.withLock { cont = c; _last = request }
        Task {
            for step in script {
                switch step {
                case .event(let e): c.yield(e)
                case .wait: await withCheckedContinuation { g in lock.withLock { gate = g } }
                case .questionThenFinish(let id, let allowed, let denied):
                    let v = await withCheckedContinuation { a in
                        lock.withLock { answers[id] = a }        // ready before anyone can answer
                        c.yield(.question(id: id, kind: .confirm, text: "Allow?", detail: "rm x", options: []))
                    }
                    c.yield(.questionClosed(id: id, outcome: v == "y" ? "Allowed" : "Denied"))
                    c.yield(.finished(text: v == "y" ? allowed : denied, status: v == "y" ? .done : .cancelled))
                }
            }
            c.finish()
        }
        return stream
    }

    func release() { lock.withLock { let g = gate; gate = nil; return g }?.resume() }

    func answer(id: UUID, questionId: String, value: String) async {
        lock.withLock { answers.removeValue(forKey: questionId) }?.resume(returning: value)
    }

    private var _cancelled: Set<UUID> = []
    var cancelled: Set<UUID> { lock.withLock { _cancelled } }

    func cancel(id: UUID) async {
        lock.withLock { _ = _cancelled.insert(id) }
        let c = lock.withLock { cont }
        c?.yield(.finished(text: "Cancelled", status: .cancelled)); c?.finish()
    }
}

struct FakeScreenshots: Screenshotting {
    func captureMainDisplayJPEG(width: Int, quality: Double) async throws -> Data { Data([0xFF, 0xD8, 0xFF]) }
}

/// Collects what the coordinator sends to the phone.
actor Outbox {
    var messages: [ServerMessage] = []
    func add(_ m: ServerMessage) { messages.append(m) }
    func waitFor(_ pred: @Sendable ([ServerMessage]) -> Bool, timeout: Double = 5) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if pred(messages) { return true }; try? await Task.sleep(for: .milliseconds(20)) }
        return pred(messages)
    }
}

func tempFile(_ name: String) -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString).json")
}

extension ServerMessage {
    var seq: Int? {
        switch self {
        case .step(_, let s, _), .partial(_, let s, _), .answer(_, let s, _, _), .question(_, let s, _, _, _, _, _),
             .questionClosed(_, let s, _, _), .screenshot(_, let s, _): return s
        default: return nil
        }
    }
}

let fixtures = Bundle.module.url(forResource: "Fixtures", withExtension: nil)!

/// Runs a request, letting `onEvent` react (e.g. answer questions), and returns every event.
func collect(_ b: some AgentBackend, _ text: String, folder: URL? = nil, id: UUID = UUID(),
             onEvent: @escaping @Sendable (AgentEvent) async -> Void = { _ in }) async throws -> [AgentEvent] {
    var out: [AgentEvent] = []
    for try await e in b.run(AgentRequest(id: id, text: text, folder: folder, resumeToken: nil)) {
        out.append(e)
        await onEvent(e)
    }
    return out
}
