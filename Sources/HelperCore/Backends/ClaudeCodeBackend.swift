import Foundation
import RemoteCore

/// Runs `claude -p` in a folder, streaming steps, with risky tools approved on the phone through `remote-hook`.
public final class ClaudeCodeBackend: AgentBackend, @unchecked Sendable {
    public let kind = Backend.claudeCode
    private let claudePath: URL?
    private let hookExecutable: URL
    private let hookServer: HookServer
    private let runs = CLIRuns()

    public init(claudePath: URL? = nil, hookExecutable: URL, hookServer: HookServer) {
        self.claudePath = claudePath ?? ToolLocator.find("claude")
        self.hookExecutable = hookExecutable; self.hookServer = hookServer
        let server = hookServer
        Task { [weak self] in
            await server.setHandler { [weak self] q in
                guard let self, let run = self.runs[q.requestId] else { return false }
                return await run.ask(text: "Allow \(q.toolName)?", detail: q.detail)
            }
        }
    }

    public func isAvailable() async -> Bool { claudePath != nil }

    public func run(_ request: AgentRequest) -> AsyncThrowingStream<AgentEvent, Error> {
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: AgentEvent.self)
        let run = CLIRun(requestId: request.id, continuation: continuation, name: "Claude Code")
        runs.add(run)
        guard let claude = claudePath else {
            run.finish(.finished(text: "Claude Code isn't installed on this Mac.", status: .failed)); return stream
        }
        guard let folder = request.folder else {
            run.finish(.finished(text: "Pick a folder for Claude Code to work in.", status: .failed)); return stream
        }
        guard FileManager.default.isExecutableFile(atPath: hookExecutable.path) else {
            run.finish(.finished(text: "Tether's approval hook is missing; reinstall Tether.", status: .failed)); return stream
        }
        let server = hookServer, hook = hookExecutable
        Task {
            guard await server.isListening else {
                run.finish(.finished(text: "Tether's approval service isn't running, so Claude Code can't ask your phone.", status: .failed))
                return
            }
            var env = ToolLocator.environment()
            env["TETHER_SOCKET"] = server.socketURL.path
            env["TETHER_REQUEST"] = request.id.uuidString
            env["TETHER_FOLDER"] = folder.path
            run.start(executable: claude, arguments: Self.arguments(text: request.text, hookPath: hook.path, resumeToken: request.resumeToken),
                      environment: env, folder: folder, parse: ClaudeStreamParser.parse)
        }
        return stream
    }

    /// The prompt goes after `--` so it can never be read as a flag. Only user-level settings load,
    /// so a project's own .claude settings can't add hooks or permissions that skip the phone.
    public static func arguments(text: String, hookPath: String, resumeToken: String?) -> [String] {
        let quoted = "'" + hookPath.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let settings: [String: Any] = ["hooks": ["PreToolUse": [["matcher": "*", "hooks": [["type": "command", "command": quoted + " || exit 2", "timeout": 125]]]]]]
        let settingsJSON = String(decoding: (try? JSONSerialization.data(withJSONObject: settings, options: [.withoutEscapingSlashes])) ?? Data(), as: UTF8.self)
        var args = ["-p", "--output-format", "stream-json", "--verbose", "--permission-mode", "default",
                    "--setting-sources", "user", "--settings", settingsJSON]
        if let token = resumeToken, token.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) { args += ["--resume", token] }
        return args + ["--", text]
    }

    public func answer(id: UUID, questionId: String, value: String) async { runs[id]?.answer(questionId: questionId, value: value) }
    public func cancel(id: UUID) async { runs[id]?.cancel() }
}

/// The runs in progress, by request.
final class CLIRuns: @unchecked Sendable {
    private let lock = NSLock()
    private var runs: [UUID: CLIRun] = [:]
    subscript(id: UUID) -> CLIRun? { lock.withLock { runs[id] } }
    func add(_ r: CLIRun) {
        r.onEnd = { [weak self] id in self?.lock.withLock { _ = self?.runs.removeValue(forKey: id) } }
        lock.withLock { runs[r.requestId] = r }
    }
}

/// One run of a command-line agent (Claude Code or Codex) with optional phone approvals.
final class CLIRun: @unchecked Sendable {
    let requestId: UUID
    private let name: String
    private let lock = NSLock()
    private let continuation: AsyncThrowingStream<AgentEvent, Error>.Continuation
    private var runner: ProcessRunner?
    private var waiting: [String: CheckedContinuation<Bool, Never>] = [:]
    private var choosing: [String: (options: [String], done: CheckedContinuation<String?, Never>)] = [:]
    var onEnd: (@Sendable (UUID) -> Void)?
    /// For work that isn't one process of ours.
    var onCancel: (@Sendable () -> Void)?
    private var finished = false
    private let questionTimeout: TimeInterval

    static let defaultQuestionTimeout: TimeInterval = 110

    init(requestId: UUID, continuation: AsyncThrowingStream<AgentEvent, Error>.Continuation, name: String,
         questionTimeout: TimeInterval = CLIRun.defaultQuestionTimeout) {
        self.requestId = requestId; self.continuation = continuation; self.name = name; self.questionTimeout = questionTimeout
    }

    func start(executable: URL, arguments: [String], environment: [String: String], folder: URL?, stdin: Data? = nil, parse: @escaping @Sendable (String) -> [AgentEvent]) {
        let r = ProcessRunner(executable: executable, arguments: arguments, environment: environment, currentDirectory: folder)
        guard lock.withLock({ () -> Bool in if finished { return false }; runner = r; return true }) else { return }
        do { try r.start(stdin: stdin) } catch {
            finish(.finished(text: "Couldn't start \(name): \(error)", status: .failed)); return
        }
        if lock.withLock({ finished }) { r.terminate(); return }   // cancelled while starting
        follow(r, parse: parse)
    }

    /// Continues with a process that was started early and has just been given this request. `otherwise`: it ended without a word.
    func take(_ r: ProcessRunner, parse: @escaping @Sendable (String) -> [AgentEvent], otherwise: @escaping @Sendable () -> Void) {
        guard lock.withLock({ () -> Bool in if finished { return false }; runner = r; return true }) else { r.terminate(); return }
        follow(r, parse: parse, otherwise: otherwise)
    }

    private func follow(_ r: ProcessRunner, parse: @escaping @Sendable (String) -> [AgentEvent], otherwise: (@Sendable () -> Void)? = nil) {
        Task { [weak self] in
            var silent = true
            for await line in r.lines {
                guard let self else { return }
                silent = false
                for e in parse(line) {
                    if case .finished = e { self.finish(e) } else { self.emit(e) }
                }
            }
            if silent, let otherwise { otherwise(); return }
            self?.finish(.finished(text: "\(self?.name ?? "The agent") stopped without an answer.", status: .failed))
        }
    }

    /// Shows a confirm question on the phone and waits for the answer (no answer in time = no).
    func ask(text: String, detail: String) async -> Bool {
        let qid = UUID().uuidString
        let timeout = questionTimeout
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            self?.resolve(qid, allow: false, outcome: "No answer in time")
        }
        return await withCheckedContinuation { c in
            // Wait for the answer before showing the question, so even an instant answer is caught.
            let closed = lock.withLock { () -> Bool in if finished { return true }; waiting[qid] = c; return false }
            if closed { c.resume(returning: false); return }
            emit(.question(id: qid, kind: .confirm, text: text, detail: detail, options: []))
        }
    }

    /// Lets the person choose on the phone. Always shown, even when Tether doesn't ask before acting. Nil: no answer.
    func choose(_ text: String, options: [String]) async -> String? {
        let qid = UUID().uuidString
        let timeout = questionTimeout
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            self?.resolveChoice(qid, nil, outcome: "No answer in time")
        }
        return await withCheckedContinuation { c in
            let closed = lock.withLock { () -> Bool in if finished { return true }; choosing[qid] = (options, c); return false }
            if closed { c.resume(returning: nil); return }
            emit(.question(id: qid, kind: .pick, text: text, detail: nil, options: options))
        }
    }

    private func resolveChoice(_ qid: String, _ value: String?, outcome: String) {
        guard let c = lock.withLock({ choosing.removeValue(forKey: qid) }) else { return }
        emit(.questionClosed(id: qid, outcome: outcome))
        c.done.resume(returning: value)
    }

    private func resolve(_ qid: String, allow: Bool, outcome: String) {
        guard let c = lock.withLock({ waiting.removeValue(forKey: qid) }) else { return }
        emit(.questionClosed(id: qid, outcome: outcome))
        c.resume(returning: allow)
    }

    func answer(questionId: String, value: String) {
        if let options = lock.withLock({ choosing[questionId]?.options }) {
            guard let i = Int(value), options.indices.contains(i) else { return }
            resolveChoice(questionId, options[i], outcome: options[i])
            return
        }
        let yes = value == "y"
        resolve(questionId, allow: yes, outcome: yes ? "Allowed" : "Denied")
    }

    func emit(_ e: AgentEvent) { if lock.withLock({ !finished }) { continuation.yield(e) } }

    func finish(_ e: AgentEvent) {
        let open: [(String, CheckedContinuation<Bool, Never>)]? = lock.withLock {
            guard !finished else { return nil }
            finished = true
            let o = waiting.map { ($0.key, $0.value) }; waiting = [:]
            return o
        }
        guard let open else { return }
        for (id, c) in lock.withLock({ () -> [String: (options: [String], done: CheckedContinuation<String?, Never>)] in let o = choosing; choosing = [:]; return o }) {
            continuation.yield(.questionClosed(id: id, outcome: "No answer in time")); c.done.resume(returning: nil)
        }
        for (id, c) in open { continuation.yield(.questionClosed(id: id, outcome: "No answer in time")); c.resume(returning: false) }
        continuation.yield(e)
        continuation.finish()
        onEnd?(requestId)
    }

    /// Done, with this answer: whatever is still running stops.
    func end(_ text: String) {
        finish(.finished(text: text, status: .done))
        lock.withLock { runner }?.terminate()
    }

    func cancel() {
        onCancel?()
        lock.withLock { runner }?.terminate()
        finish(.finished(text: "Cancelled", status: .cancelled))
    }
}

/// Finds command-line tools the way a login shell would (apps launched from Finder get a bare PATH).
public enum ToolLocator {
    public static var searchPath: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var dirs = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        let nvm = "\(home)/.nvm/versions/node"
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvm) {
            dirs += versions.sorted(by: >).map { "\(nvm)/\($0)/bin" }
        }
        let existing = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        return dirs + existing.filter { !dirs.contains($0) }
    }

    public static func find(_ name: String) -> URL? {
        searchPath.map { URL(fileURLWithPath: $0).appendingPathComponent(name) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    public static func environment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = searchPath.joined(separator: ":")
        return env
    }
}
