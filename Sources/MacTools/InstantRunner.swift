import Foundation
import AppKit

/// Carries out instant commands.
public enum InstantRunner {
    public static func run(_ c: InstantCommand) async throws -> String {
        try Task.checkCancellation()
        switch c {
        case .undo: throw ToolError("No recent Tether action to undo.")
        case .openApp(let name): return "Opened \(try await Apps.open(name))."
        case .openSite(let name, let url): try Apps.openSite(url); return "Opened \(url.host?.replacingOccurrences(of: "www.", with: "") ?? name)."
        case .media(let m): return try Media.control(m)
        case .volume(let v): return try Media.volume(v)
        case .arrange(let p): return try await Windows.arrange(p)
        case .calendar(let d): return try await Calendars.list(Calendars.range(d))
        case .calculate(let e): return try calculate(e)
        case .note(let text):
            // Values go in as arguments, never into the script itself.
            _ = try Shell.script("on run argv\ntell application \"Notes\"\nset n to make new note with properties {body:item 1 of argv}\nshow n\nactivate\nend tell\nend run", [noteBody(text)])
            return "Made a note: \(text)"
        case .search(let q, let app):
            let url = searchURL(q)
            if let app, let (_, appURL) = try? Apps.url(app) {
                let c = NSWorkspace.OpenConfiguration(); c.activates = true
                _ = try await NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: c)
            } else { try Apps.openSite(url) }
            return "Searched for \(q)."
        case .press(let keys):
            let screen = Screen()
            // What's in front may have changed since the request was understood.
            guard case .allow = ActionGuard.press(keys, focus: await screen.focused()) else { throw ToolError("Something else is in front now. Try again.") }
            try await screen.press(keys)
            return "Done."
        case .scroll(let down, let pages):
            try await Screen().scroll(down: down, amount: max(1, Int((pages * 5).rounded())))
            return "Scrolled \(down ? "down" : "up")."
        }
    }

    public static func searchURL(_ q: String) -> URL {
        var c = URLComponents(string: "https://www.google.com/search")!
        c.percentEncodedQueryItems = [URLQueryItem(name: "q", value: q.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))))]
        return c.url!
    }

    /// Notes takes its body as HTML: text stays text.
    public static func noteBody(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    /// Digits and + - * / only (the parser guarantees it); done here rather than by NSExpression, which can run other things.
    public static func calculate(_ e: String) throws -> String {
        var numbers: [Double] = [], ops: [Character] = []
        var current = ""
        for ch in e {
            if "+-*/".contains(ch), !current.isEmpty, current != "-" { guard let n = Double(current) else { throw ToolError("That isn't a sum.") }; numbers.append(n); ops.append(ch); current = "" }
            else { current.append(ch) }
        }
        guard let n = Double(current) else { throw ToolError("That isn't a sum.") }
        numbers.append(n)
        var i = 0
        while i < ops.count {
            if ops[i] == "*" || ops[i] == "/" {
                if ops[i] == "/", numbers[i + 1] == 0 { throw ToolError("You can't divide by zero.") }
                numbers[i] = ops[i] == "*" ? numbers[i] * numbers[i + 1] : numbers[i] / numbers[i + 1]
                numbers.remove(at: i + 1); ops.remove(at: i)
            } else { i += 1 }
        }
        var total = numbers[0]
        for (op, n) in zip(ops, numbers.dropFirst()) { total += op == "+" ? n : -n }
        return total.formatted(.number.precision(.fractionLength(0...6)))
    }
}
