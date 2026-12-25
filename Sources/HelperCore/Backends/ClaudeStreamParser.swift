import Foundation
import RemoteCore

/// Turns `claude -p --output-format stream-json --verbose` lines into events.
public enum ClaudeStreamParser {
    static let quietTools: Set<String> = ["ToolSearch", "TodoWrite"]

    public static func parse(_ line: String) -> [AgentEvent] {
        guard let j = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], let type = j["type"] as? String else { return [] }
        switch type {
        case "system":
            if j["subtype"] as? String == "init", let sid = j["session_id"] as? String { return [.sessionToken(sid)] }
            return []
        case "assistant":
            let content = (j["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            return content.compactMap { c in
                switch c["type"] as? String {
                case "tool_use":
                    guard let name = c["name"] as? String, !quietTools.contains(name) else { return nil }
                    return .step("\(name): \(HookPolicy.summary(tool: name, input: c["input"] as? [String: Any] ?? [:]))")
                case "text":
                    guard let t = c["text"] as? String, !t.isEmpty else { return nil }
                    return .partial(t)
                default: return nil
                }
            }
        case "result":
            let isError = j["is_error"] as? Bool ?? false
            let sub = j["subtype"] as? String ?? "error"
            let text = (j["result"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (isError ? "Claude Code failed (\(sub))." : "Done.")
            let cost = (j["total_cost_usd"] as? Double).map { [AgentEvent.usage(how: "Claude Code", costUSD: $0)] } ?? []
            return cost + [.finished(text: text, status: isError ? .failed : .done)]
        default:
            return []
        }
    }
}
