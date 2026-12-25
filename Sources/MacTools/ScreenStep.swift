import Foundation

/// One of several actions done in one go. All are read before any is done, so a mistake in the last doesn't leave the first half-finished.
public enum ScreenStep: Equatable, Sendable {
    case click(number: Int, double: Bool, right: Bool)
    case type(text: String, number: Int?, replace: Bool)
    case press(String)
    case scroll(down: Bool, amount: Int)
    case wait

    public static let most = 8

    public static func parse(_ all: [[String: Any]]) throws -> [ScreenStep] {
        guard !all.isEmpty, all.count <= most else { throw ToolError("Give 1 to \(most) steps.") }
        return try all.enumerated().map { i, s in
            func bad(_ why: String) -> ToolError { ToolError("Step \(i + 1): \(why) Nothing was done.") }
            let n = (s["number"] as? NSNumber)?.intValue ?? (s["number"] as? String).flatMap(Int.init)
            switch s["do"] as? String {
            case "click":
                guard let n else { throw bad("which number?") }
                return .click(number: n, double: s["double"] as? Bool ?? false, right: s["right"] as? Bool ?? false)
            case "type":
                guard let t = s["text"] as? String, !t.isEmpty else { throw bad("type what?") }
                return .type(text: t, number: n, replace: s["replace"] as? Bool ?? false)
            case "press":
                guard let k = s["keys"] as? String, (try? Screen.parseKeys(k)) != nil else { throw bad("press what?") }
                return .press(k)
            case "scroll":
                guard let d = s["direction"] as? String, ["up", "down"].contains(d) else { throw bad("up or down?") }
                return .scroll(down: d == "down", amount: (s["amount"] as? NSNumber)?.intValue ?? 5)
            case "wait": return .wait
            default: throw bad("that isn't something Tether can do.")
            }
        }
    }
}
