import Foundation
import RemoteCore

/// Turns `codex exec --json` lines into events. The last agent message becomes the answer when the turn completes.
public struct CodexEventParser: Sendable {
    private var lastMessage: String?
    public init() {}

    public mutating func parse(_ line: String) -> [AgentEvent] {
        guard let j = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], let type = j["type"] as? String else { return [] }
        switch type {
        case "thread.started":
            return (j["thread_id"] as? String).map { [.sessionToken($0)] } ?? []
        case "item.started", "item.completed":
            guard let item = j["item"] as? [String: Any] else { return [] }
            switch item["type"] as? String {
            case "command_execution":
                guard type == "item.started", let cmd = item["command"] as? String else { return [] }
                return [.step("Run: " + Self.unwrapShell(cmd))]
            case "file_change":
                let changes = item["changes"] as? [[String: Any]] ?? []
                return changes.compactMap { ($0["path"] as? String).map { .step("Edit: " + ($0 as NSString).lastPathComponent) } }
            case "agent_message":
                guard type == "item.completed", let t = item["text"] as? String else { return [] }
                lastMessage = t
                return [.partial(t)]
            default: return []
            }
        case "turn.completed":
            return [.finished(text: lastMessage ?? "Done.", status: .done)]
        case "turn.failed":
            let msg = (j["error"] as? [String: Any])?["message"] as? String ?? "Codex failed."
            return [.finished(text: msg, status: .failed)]
        case "error":
            // It retries by itself when the connection drops.
            if (j["message"] as? String ?? "").localizedCaseInsensitiveContains("reconnecting") { return [] }
            return [.finished(text: j["message"] as? String ?? "Codex failed.", status: .failed)]
        default:
            return []
        }
    }

    /// `/bin/zsh -lc 'ls -la'` → `ls -la`
    static func unwrapShell(_ cmd: String) -> String {
        for prefix in ["/bin/zsh -lc ", "/bin/bash -lc ", "bash -lc ", "zsh -lc "] where cmd.hasPrefix(prefix) {
            var rest = String(cmd.dropFirst(prefix.count))
            if rest.count >= 2, rest.first == "'", rest.last == "'" { rest = String(rest.dropFirst().dropLast()) }
            return rest
        }
        return cmd
    }
}
