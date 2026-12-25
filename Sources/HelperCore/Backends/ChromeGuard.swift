import Foundation
import MacTools

/// Checks each thing Claude does in Chrome. It clicks by reference ("ref_7"), so this knows the name of what's being
/// clicked and can ask the phone before buying, sending or deleting. Whatever it can't identify is refused or asked about.
/// Page content can lie, so names come only from the page tools' own listings, and a doubtful name only ever makes it stricter.
final class ChromeGuard: @unchecked Sendable {
    static let prefix = "mcp__claude-in-chrome__"
    static let allowedTools = ["computer", "find", "form_input", "get_page_text", "navigate", "read_page", "tabs_close_mcp", "tabs_context_mcp", "tabs_create_mcp"]
    /// Run scripts, upload files, or bundle actions where they can't be checked one by one.
    static let blockedTools = ["browser_batch", "javascript_tool", "file_upload", "upload_image", "read_network_requests", "read_console_messages", "gif_creator",
                               "list_connected_browsers", "select_browser", "switch_browser", "resize_window"]

    struct Thing: Hashable { var role: String, name: String }
    private let lock = NSLock()
    /// "tab:ref" → everything it's been called.
    private var things: [String: Set<Thing>] = [:]
    /// tab → its site
    private var sites: [String: String] = [:]
    /// tab → its exact address
    private var pages: [String: String] = [:]
    /// tab → what the keyboard goes to, when that's known.
    private var focus: [String: String] = [:]

    // MARK: Learning

    /// `ref_7 link "Learn more"` (find) or `link "Learn more" [ref_7] …` (read_page), and nothing looser.
    private static let found = try! NSRegularExpression(pattern: #"^[\s\-•*]*(ref_\d+)\s*[:|]?\s+([a-z]+)\b([^"]*)(?:"(.*)")?"#)
    private static let listed = try! NSRegularExpression(pattern: #"^[\s\-•*]*([a-z]+)\b(?:\s+"(.*)")?\s+\[(ref_\d+)\]"#)
    private static let tabLine = try! NSRegularExpression(pattern: #"^\s*[•\-*]?\s*tabId (\d+): ".*" \("([^"]*)"\)\s*$"#)

    /// One tool's result. `parts`: its text blocks; the last is Chrome's own note of which tabs are open.
    func learn(tool full: String, tab: String?, parts: [String]) {
        let tool = String(full.dropFirst(Self.prefix.count))
        guard full.hasPrefix(Self.prefix) else { return }
        lock.withLock {
            if let note = parts.last, note.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("Tab Context:") {
                for l in note.split(separator: "\n") { if let g = Self.groups(Self.tabLine, String(l)) { sites[g[0]] = URL(string: g[1])?.host ?? ""; if pages[g[0]] != g[1] { pages[g[0]] = g[1]; focus[g[0]] = nil } } }
            }
            if tool == "navigate", let tab { things = things.filter { !$0.key.hasPrefix(tab + ":") }; focus[tab] = nil }
            guard ["find", "read_page"].contains(tool), let tab else { return }
            for part in parts where !part.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("Tab Context:") {
                for l in part.split(separator: "\n").map(String.init) {
                    if let g = Self.groups(Self.found, l) { 
                        // Words outside the quotes count as another name, so they can only make it stricter.
                        let rest = g[2].trimmingCharacters(in: .whitespaces)
                        for name in g[3].isEmpty ? [rest] : rest.isEmpty ? [g[3]] : [g[3], rest, "\(rest) \(g[3])"] { things["\(tab):\(g[0])", default: []].insert(Thing(role: g[1], name: name)) }
                    }
                    else if let g = Self.groups(Self.listed, l) { things["\(tab):\(g[2])", default: []].insert(Thing(role: g[0], name: g[1])) }
                }
            }
        }
    }

    private static func groups(_ r: NSRegularExpression, _ s: String) -> [String]? {
        guard let m = r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (1..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" }
    }

    // MARK: Checking

    func review(tool full: String, input json: String?) -> ActionGuard.Verdict {
        let tool = String(full.dropFirst(Self.prefix.count))
        guard full.hasPrefix(Self.prefix), Self.allowedTools.contains(tool) else { return .refuse("Tether doesn't use that tool.") }
        let input = json.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:]
        let tab = Self.tab(input) ?? ""
        return lock.withLock {
            switch tool {
            case "navigate": return Self.navigate(input["url"] as? String ?? "")
            case "form_input":
                guard let ref = input["ref"] as? String, let what = things["\(tab):\(ref)"] else { return .refuse("Use find or read_page first, then fill it in by ref.") }
                if what.contains(where: { $0.name.range(of: #"password|passcode|card number|cvv|cvc|security code"#, options: [.regularExpression, .caseInsensitive]) != nil }) {
                    return .refuse("Tether doesn't fill in passwords or cards. Ask the person to.")
                }
                focus[tab] = isSearch(what) ? "search" : nil
                return .allow
            case "computer": return computer(input, tab)
            default: return .allow
            }
        }
    }

    private func computer(_ input: [String: Any], _ tab: String) -> ActionGuard.Verdict {
        let text = input["text"] as? String ?? ""
        switch input["action"] as? String ?? "" {
        case "screenshot", "zoom", "scroll", "scroll_to", "wait", "hover": return .allow
        case "left_click", "double_click", "triple_click":
            guard let ref = input["ref"] as? String else { return .refuse("Click by ref, so Tether can see what it is: use find or read_page first.") }
            guard let what = things["\(tab):\(ref)"], !what.isEmpty else { return .refuse("Use find or read_page first to see what \(ref) is.") }
            focus[tab] = isSearch(what) ? "search" : nil
            let name = what.map(\.name).filter { !$0.isEmpty }.joined(separator: " / ")
            let reading = what.allSatisfy { ["textbox", "searchbox", "combobox"].contains($0.role) }
            if name.isEmpty { return reading ? .allow : .ask("Click something with no name on \(site(tab))?") }
            return what.contains { ActionGuard.isRisky(label: $0.name, content: $0.role == "link") } && !what.allSatisfy { ["textbox", "searchbox"].contains($0.role) }
                ? .ask("Click “\(name.prefix(80))” on \(site(tab))?") : .allow
        case "key":
            let keys = text.lowercased()
            let presses = ["return", "enter", "space"].contains { keys.contains($0) } || keys.trimmingCharacters(in: .whitespaces).isEmpty
            if keys.contains("tab") { focus[tab] = nil }
            guard presses else { return .allow }
            // Return presses whatever has the focus. In a search box, that's a search.
            // Only once: after it, the focus could be anywhere.
            let searching = focus.removeValue(forKey: tab) == "search" && ["return", "enter"].contains(keys.trimmingCharacters(in: .whitespaces)) && ((input["repeat"] as? NSNumber)?.intValue ?? 1) == 1
            return searching ? .allow : .ask("Press \(text) on \(site(tab))? This may send or confirm something.")
        case "type":
            let breaks = text.unicodeScalars.contains { CharacterSet.newlines.contains($0) || CharacterSet.controlCharacters.contains($0) }
            let searching = breaks && focus.removeValue(forKey: tab) == "search" && ActionGuard.clean(text) == text && ActionGuard.isOneLine(text)
            return breaks && !searching ? .ask("Type this on \(site(tab)) and send it?\n\n\(text.prefix(500))") : .allow
        default: return .refuse("Tether doesn't do that on web pages.")        // dragging, right-clicking, anything new
        }
    }

    private func isSearch(_ what: Set<Thing>) -> Bool {
        what.allSatisfy { ["searchbox", "textbox", "combobox"].contains($0.role) && ($0.role == "searchbox" && $0.name.isEmpty || $0.name.range(of: "search", options: .caseInsensitive) != nil) }
    }

    /// Web pages only: http or https, or a bare address that can only be one (a dotted name, an IP address or localhost).
    private static func navigate(_ raw: String) -> ActionGuard.Verdict {
        let no = ActionGuard.Verdict.refuse("Only web pages.")
        let url = raw.trimmingCharacters(in: .whitespaces)
        if ["back", "forward"].contains(url.lowercased()) { return .allow }
        // Browsers drop tabs and line breaks inside an address, so one could hide "javascript:".
        guard !url.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.whitespacesAndNewlines.contains($0) || $0 == "\\" }) else { return no }
        let bare = url.range(of: #"^(localhost|[a-z0-9-]+(\.[a-z0-9-]+)+)(:\d{1,5})?([/?#]|$)"#, options: [.regularExpression, .caseInsensitive]) != nil
        guard let c = URLComponents(string: bare ? "https://" + url : url), ["http", "https"].contains(c.scheme?.lowercased()), !(c.host ?? "").isEmpty,
              c.user == nil, c.password == nil else { return no }
        return .allow
    }

    private func site(_ tab: String) -> String {
        let h = sites[tab] ?? ""
        return h.isEmpty ? "this page" : h.replacingOccurrences(of: "www.", with: "")
    }

    static func tab(_ input: [String: Any]) -> String? { (input["tabId"] as? NSNumber)?.stringValue ?? input["tabId"] as? String }
}
