import Foundation
import RemoteCore

/// Runs `codex exec` sandboxed to the request folder. Codex's exec mode never asks for approval;
/// anything outside the folder is refused by its sandbox.
public final class CodexBackend: AgentBackend, @unchecked Sendable {
    public let kind = Backend.codex
    private let codexPath: URL?
    private let runs = CLIRuns()

    public init(codexPath: URL? = nil) { self.codexPath = codexPath ?? ToolLocator.find("codex") }

    public func isAvailable() async -> Bool { codexPath != nil }

    public func run(_ request: AgentRequest) -> AsyncThrowingStream<AgentEvent, Error> {
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: AgentEvent.self)
        let run = CLIRun(requestId: request.id, continuation: continuation, name: "Codex")
        runs.add(run)
        guard let codex = codexPath else {
            run.finish(.finished(text: "Codex isn't installed on this Mac.", status: .failed)); return stream
        }
        guard let folder = request.folder else {
            run.finish(.finished(text: "Pick a folder for Codex to work in.", status: .failed)); return stream
        }
        let parser = ParserBox()
        run.start(executable: codex, arguments: Self.arguments(text: request.text, folder: folder, resumeToken: request.resumeToken),
                  environment: ToolLocator.environment(), folder: folder, parse: { parser.parse($0) })
        return stream
    }

    /// The prompt goes after `--` so it can never be read as a flag. Always sandboxed to the folder.
    public static func arguments(text: String, folder: URL, resumeToken: String?) -> [String] {
        if let token = resumeToken, !token.isEmpty, token.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }), token.first != "-" {
            return ["exec", "resume", "--json", "--skip-git-repo-check", "-c", "sandbox_mode=\"workspace-write\"", "--", token, text]
        }
        return ["exec", "--json", "--skip-git-repo-check", "--sandbox", "workspace-write", "-C", folder.path, "--", text]
    }

    public func answer(id: UUID, questionId: String, value: String) async {}
    public func cancel(id: UUID) async { runs[id]?.cancel() }
}

/// Holds the stateful parser for one run's line callback.
final class ParserBox: @unchecked Sendable {
    private let lock = NSLock()
    private var parser = CodexEventParser()
    func parse(_ line: String) -> [AgentEvent] { lock.withLock { parser.parse(line) } }
}
