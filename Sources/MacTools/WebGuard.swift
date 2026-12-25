import Foundation

/// Something on a web page, as Tether for Chrome found it in the page itself.
public struct WebThing: Codable, Sendable, Equatable {
    public var name: String, role: String
    /// The site, from the browser rather than the page.
    public var site: String
    /// Sends a form when clicked.
    public var submits: Bool
    /// Somewhere to type; and if so, whether Return there only searches.
    public var field: Bool, search: Bool
    /// A password, card number or one-time code.
    public var secret: Bool
    public var download: Bool
    /// Where a link goes, if it isn't a web page ("mailto:").
    public var scheme: String
    /// Changes if it becomes something else between the check and the click.
    public var mark: String
    public init(name: String, role: String, site: String = "example.com", submits: Bool = false, field: Bool = false, search: Bool = false, secret: Bool = false, download: Bool = false, scheme: String = "", mark: String = "") {
        self.name = name; self.role = role; self.site = site; self.submits = submits; self.field = field; self.search = search; self.secret = secret; self.download = download; self.scheme = scheme; self.mark = mark
    }
}

public enum WebGuard {
    public static func click(_ t: WebThing) -> ActionGuard.Verdict {
        if !t.scheme.isEmpty && !["mailto:", "tel:"].contains(t.scheme.lowercased()) {
            return .refuse("Only web links and confirmed email or phone links are supported. Open this link manually if you trust it.")
        }
        if !t.scheme.isEmpty { return .ask("Open “\(t.name.prefix(80))” (\(t.scheme)) from \(t.site)?") }
        if t.field { return .allow }                    // only puts the cursor there
        if t.name.trimmingCharacters(in: .whitespaces).isEmpty { return .ask("Click something with no name on \(t.site)?") }
        if t.download { return .ask("Download “\(t.name.prefix(80))” from \(t.site)?") }
        if t.submits, !t.search { return .ask("Send this form on \(t.site)? (“\(t.name.prefix(80))”)") }
        return ActionGuard.isRisky(label: t.name, content: t.role == "link") ? .ask("Click “\(t.name.prefix(80))” on \(t.site)?") : .allow
    }

    public static func type(_ t: WebThing, _ text: String, enter: Bool) -> ActionGuard.Verdict {
        guard t.field else { return .refuse("That isn't something to type in.") }
        if t.secret { return .refuse("Tether doesn't fill in passwords, codes or cards. Ask the person to.") }
        return enter && !t.search ? .ask("Type this on \(t.site) and send it?\n\n\(text.prefix(500))") : .allow
    }
}
