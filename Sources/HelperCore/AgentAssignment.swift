import Foundation
import RemoteCore

/// A voice draft, never authorization to run. Resolve only a unique leaf name from
/// the current allowlist. The coordinator revalidates the pinned path on dispatch.
public struct AgentAssignment: Equatable, Sendable {
    public let backend: Backend
    public let name: String
    public let folder: String?
    public let task: String

    public var confirmation: String {
        guard let folder else {
            return "I couldn’t match “\(name)” to one allowed folder. Choose a folder in Agents."
        }
        let agent = backend == .codex ? "Codex" : "Claude Code"
        return "Ask \(agent) in \((folder as NSString).lastPathComponent) to \(task)"
    }

    public static func parse(_ text: String, folders: [String]) -> Self? {
        let command = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = try? /(?i)(?:please +)?ask +(codex|claude(?: +code)?) +in +(.+?) +to +(.+)/.wholeMatch(in: command) else { return nil }
        let name = match.2.trimmingCharacters(in: .whitespaces)
        let task = match.3.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !task.isEmpty else { return nil }
        let matching = folders.filter { ($0 as NSString).lastPathComponent.caseInsensitiveCompare(name) == .orderedSame }
        return Self(backend: match.1.lowercased() == "codex" ? .codex : .claudeCode,
                    name: name, folder: matching.count == 1 ? matching.first : nil, task: task)
    }
}
