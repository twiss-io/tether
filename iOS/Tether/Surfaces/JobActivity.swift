import ActivityKit
import Foundation

/// No prompts, files, device names, transcripts or answers on a public lock screen.
struct JobActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Phase: String, Codable { case running, waiting, done, stopped, failed }
        let phase: Phase
        let steps: Int
        let count: Int
        let request: UUID
        var heading: String {
            switch phase {
            case .running: count > 1 ? "\(count) tasks running" : "Mac at work"
            case .waiting: "Needs your answer"
            case .done: "Finished"
            case .stopped: "Stopped"
            case .failed: "Check the result"
            }
        }
        var detail: String {
            if phase == .waiting { return "Open Tether to review" }
            if count > 1 { return "Open Tether to view tasks" }
            return steps == 0 ? "Open Tether for details" : "\(steps) " + (steps == 1 ? "step" : "steps")
        }
        var url: URL? { URL(string: "tether://job/" + request.uuidString) }
    }
    let started: Date

    static func requestID(_ url: URL) -> UUID? {
        guard url.scheme == "tether", url.host == "job", url.query == nil, url.fragment == nil,
              url.user == nil, url.password == nil, url.port == nil, url.pathComponents.count == 2 else { return nil }
        return UUID(uuidString: url.lastPathComponent)
    }
}
