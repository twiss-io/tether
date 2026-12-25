import Foundation
import Testing
@testable import MacTools

private let parser = InstantParser(apps: ["Google Chrome", "Safari", "Notes", "Spotify", "Slack", "Terminal", "Calendar", "Music", "Microsoft Word", "Visual Studio Code"])

@Test func opensAppsAndSites() {
    #expect(parser.parse("Open Spotify") == .openApp("Spotify"))
    #expect(parser.parse("Can you open Chrome for me please?") == .openApp("Google Chrome"))
    #expect(parser.parse("Hey, launch word") == .openApp("Microsoft Word"))
    #expect(parser.parse("Open up my YouTube") == .openSite(name: "youtube", url: URL(string: "https://www.youtube.com")!))
    #expect(parser.parse("open openai.com") == .openSite(name: "openai.com", url: URL(string: "https://openai.com")!))
}

@Test func musicAndVolume() {
    #expect(parser.parse("Pause the music") == .media(.pause))
    #expect(parser.parse("play") == .media(.play))
    #expect(parser.parse("Skip this song") == .media(.next))
    #expect(parser.parse("set the volume to 30%") == .volume(.set(30)))
    #expect(parser.parse("Volume 250") == nil)
    #expect(parser.parse("turn it down") == .volume(.down))
    #expect(parser.parse("mute") == .volume(.mute))
}

@Test func arrangesWindows() {
    #expect(parser.parse("Put Chrome on the left and Slack on the right") == .arrange([.init("Google Chrome", .left), .init("Slack", .right)]))
    #expect(parser.parse("Split my terminal and chrome side by side") == .arrange([.init("Terminal", .left), .init("Google Chrome", .right)]))
    #expect(parser.parse("move notes to the right") == .arrange([.init("Notes", .right)]))
    #expect(parser.parse("make Notes full screen") == .arrange([.init("Notes", .full)]))
    #expect(parser.parse("maximize safari") == .arrange([.init("Safari", .full)]))
}

@Test func calendarAndSums() {
    #expect(parser.parse("What's on my calendar today?") == .calendar(.today))
    #expect(parser.parse("do I have any meetings tomorrow") == .calendar(.tomorrow))
    #expect(parser.parse("What's 16 times 5?") == .calculate("16*5"))
    #expect(parser.parse("what is 10 divided by 4") == .calculate("10/4"))
}

@Test(arguments: ["Can you play the 2nd video", "Play song number 18", "Open the file I edited yesterday", "Open YouTube and play lofi", "Play something calm on Spotify",
                  "Put Safari on the left and my trip notes on the right", "Email Sam that I'm late", "What's on my screen?", "Stop", "Hi", "Delete everything",
                  "Can you look into my calendar and tell me if there are any events I should know for next week", "Turn up for what", "open sesame", "what is love", "make notes"])
func everythingElseGoesToClaude(_ text: String) {
    let c = parser.parse(text)
    #expect(c == nil, "\(text) → \(String(describing: c))")
}

@Test func risksAreCaughtByName() {
    for l in ["Buy Now", "Place your order", "Send", "Delete", "Move to Trash", "Post", "Pay $30", "Confirm"] { #expect(ActionGuard.isRisky(label: l), "\(l)") }
    for l in ["Play", "Next", "if you're building a startup, watch this", "Search", "Postcards", "Back"] { #expect(!ActionGuard.isRisky(label: l), "\(l)") }
}

@Test func longNamesOnlyExcuseContent() {
    let l = "How to send money abroad without paying any fees at all"
    #expect(!ActionGuard.isRisky(label: l, content: true) && ActionGuard.isRisky(label: l))
}

@Test func unknownThingsAreAskedAbout() {
    if case .ask = ActionGuard.click(label: "", role: "", bundleId: "") {} else { Issue.record("clicked blind") }
    if case .ask = ActionGuard.click(label: "", role: "AXButton", bundleId: "com.apple.Notes") {} else { Issue.record("clicked an unnamed button") }
    if case .ask = ActionGuard.type("hi", focus: .init(bundleId: "com.example.unknown")) {} else { Issue.record("typed somewhere unknown") }
    for id in ["com.microsoft.VSCode", "com.jetbrains.intellij", "com.raycast.macos", "com.mitchellh.ghostty"] { if case .refuse = ActionGuard.type("ls", focus: .init(bundleId: id)) {} else { Issue.record("\(id)") } }
    for t in ["hi\r", "hi\n", "hi\u{2028}", "hi\u{3}"] { if case .ask = ActionGuard.type(t, focus: .init(bundleId: "com.apple.MobileSMS")) {} else { Issue.record("sent \(t.debugDescription)") } }
    if case .refuse = ActionGuard.press("cmd+space", focus: .init(bundleId: "com.apple.Notes")) {} else { Issue.record("opened a launcher") }
    #expect(ActionGuard.type("hello", focus: .init(bundleId: "com.apple.Notes")) == .allow)
}

@Test func terminalsAndPasswordsAreOffLimits() {
    if case .refuse = ActionGuard.press("a", focus: .init(bundleId: "com.apple.Terminal")) {} else { Issue.record("typed in Terminal") }
    if case .refuse = ActionGuard.click(label: "x", role: "AXButton", bundleId: "com.apple.Passwords") {} else { Issue.record("clicked in Passwords") }
    if case .ask = ActionGuard.press("return", focus: .init(bundleId: "com.apple.MobileSMS")) {} else { Issue.record("sent a message") }
    if case .ask = ActionGuard.press("cmd+return", focus: .init(bundleId: "com.google.Chrome")) {} else { Issue.record("submitted") }
    if case .ask = ActionGuard.press("return", focus: .init(role: "AXTextField", bundleId: "com.google.Chrome")) {} else { Issue.record("pressed Return") }
    if case .refuse = ActionGuard.openFile("/tmp/x.command") {} else { Issue.record("ran a script") }
    #expect(ActionGuard.openFile("/tmp/notes.pdf") == .allow)
}

@Test func sums() throws {
    #expect(try InstantRunner.calculate("16*5") == "80")
    #expect(try InstantRunner.calculate("2+3*4-1") == "13")
    #expect(try InstantRunner.calculate("10/4") == "2.5")
    #expect(try InstantRunner.calculate("5*-2") == "-10")
    #expect(throws: ToolError.self) { try InstantRunner.calculate("1/0") }
}

@Test func windowHalvesFillTheScreenExactly() {
    let area = CGRect(x: -100, y: 25, width: 1511, height: 900)
    let l = Windows.frame(.left, in: area), r = Windows.frame(.right, in: area)
    #expect(l.maxX == r.minX && l.minX == area.minX && r.maxX == area.maxX && l.height == 900)
}

@Test func weekRanges() {
    var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Asia/Singapore")!; cal.firstWeekday = 2
    let friday = cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 17))!
    let next = Calendars.range(.nextWeek, now: friday, calendar: cal)
    #expect(next.start == cal.date(from: DateComponents(year: 2026, month: 12, day: 14)))
    #expect(Calendars.range(.thisWeek, now: friday, calendar: cal).end == next.start)
}

@Test func keyNames() throws {
    #expect(try Screen.parseKeys("cmd+shift+t").0 == 17)
    #expect(throws: ToolError.self) { try Screen.parseKeys("hyper+q") }
}

@Test func browsersAndFinderCantBeUsedToRunThings() {
    let page = ActionGuard.Focus(role: "AXWebArea", bundleId: "com.google.Chrome"), button = ActionGuard.Focus(role: "AXButton", bundleId: "com.google.Chrome")
    if case .ask = ActionGuard.press("return", focus: button) {} else { Issue.record("pressed a button") }
    if case .ask = ActionGuard.press("space", focus: button) {} else { Issue.record("pressed a button") }
    #expect(ActionGuard.press("space", focus: page) == .allow)
    for k in ["cmd+opt+i", "opt+cmd+j"] { if case .refuse = ActionGuard.press(k, focus: page) {} else { Issue.record("\(k)") } }
    if case .refuse = ActionGuard.type(" JavaScript:alert(1)", focus: page) {} else { Issue.record("ran a script") }
    if case .ask = ActionGuard.click(label: "installer", role: "AXCell", bundleId: "com.apple.finder", double: true) {} else { Issue.record("opened from Finder") }
    if case .ask = ActionGuard.click(label: "Open With", role: "AXMenuItem", bundleId: "com.apple.finder") {} else { Issue.record("opened from Finder") }
    #expect(ActionGuard.click(label: "Documents", role: "AXCell", bundleId: "com.apple.finder") == .allow)
}

@Test func returnInABrowserAlwaysAsks() {
    for role in ["AXTextField", "AXSearchField", "AXComboBox", ""] {
        let f = ActionGuard.Focus(role: role, bundleId: "com.google.Chrome")
        for t in ["cats\n", "a\r", "a\u{2028}"] { if case .ask = ActionGuard.type(t, focus: f) {} else { Issue.record("\(role) \(t.debugDescription)") } }
        #expect(ActionGuard.type("cats", focus: f) == .allow)
        for t in ["javascript:x", "java\tscript:x", "j a v a script:x", "\u{1}JavaScript:x"] { if case .refuse = ActionGuard.type(t, focus: f) {} else { Issue.record("\(t.debugDescription)") } }
        if case .refuse = ActionGuard.press("cmd+l", focus: f) {} else { Issue.record("went to the address bar") }
    }
}

@Test func webPagesAskBeforeAnythingBig() {
    func asks(_ v: ActionGuard.Verdict) -> Bool { if case .ask = v { true } else { false } }
    #expect(WebGuard.click(WebThing(name: "if you're building a startup, watch this", role: "link")) == .allow)
    #expect(WebGuard.click(WebThing(name: "Search", role: "button", submits: true, search: true)) == .allow)
    for t in [WebThing(name: "Buy now", role: "button"), WebThing(name: "OK", role: "button", submits: true), WebThing(name: "", role: "button"), WebThing(name: "Report", role: "link", download: true),
              WebThing(name: "Call", role: "link", scheme: "tel:"), WebThing(name: "Delete", role: "link")] { #expect(asks(WebGuard.click(t)), "\(t.name)") }
    let message = WebThing(name: "Message", role: "textbox", field: true), search = WebThing(name: "Search", role: "searchbox", field: true, search: true)
    #expect(WebGuard.type(message, "hi", enter: false) == .allow && asks(WebGuard.type(message, "hi", enter: true)))
    #expect(WebGuard.type(search, "cats", enter: true) == .allow)
    if case .refuse = WebGuard.type(WebThing(name: "Password", role: "textbox", field: true, secret: true), "x", enter: false) {} else { Issue.record("typed a password") }
}

// MARK: Shortcuts in the app in front

@Test func browserShortcutsNeedNoAI() {
    let p = InstantParser(apps: ["Notes"], front: "com.google.Chrome")
    for (said, keys) in [("next tab", "ctrl+tab"), ("go to the previous tab", "ctrl+shift+tab"), ("go back", "cmd+["), ("go forward", "cmd+]"), ("refresh the page", "cmd+r"),
                         ("open a new tab", "cmd+t"), ("zoom in", "cmd+="), ("zoom out", "cmd+-")] {
        #expect(p.parse(said) == .press(keys), "\(said)")
    }
}

@Test func thoseShortcutsMeanSomethingElseOutsideABrowser() {
    for front in ["com.apple.mail", "com.apple.Terminal", "com.apple.dt.Xcode", nil] {
        let p = InstantParser(apps: ["Notes"], front: front)
        for said in ["go back", "refresh", "new tab", "next tab"] { #expect(p.parse(said) == nil, "\(said) in \(front ?? "nothing")") }
    }
}

@Test func scrolling() {
    let p = InstantParser(apps: [], front: "com.apple.Preview")
    #expect(p.parse("scroll down") == .scroll(down: true, pages: 0.6))
    #expect(p.parse("scroll up a little") == .scroll(down: false, pages: 0.25))
    #expect(p.parse("scroll down two pages") == .scroll(down: true, pages: 2))
    #expect(p.parse("page down") == .scroll(down: true, pages: 1))
    #expect(p.parse("scroll down to the comments and read the first one") == nil)
    #expect(p.parse("scroll down 900 pages") == nil)
    #expect(InstantParser(apps: [], front: "com.apple.keychainaccess").parse("scroll down") == nil)
}

// MARK: Things that would cut the phone off, or reach too far

@Test func lockingAndLoggingOutAreNeverPressed() {
    for k in ["ctrl+cmd+q", "cmd+shift+q", "cmd+opt+shift+q", "cmd+opt+esc", "control+command+Q"] {
        guard case .refuse = ActionGuard.press(k, focus: .init(bundleId: "com.apple.Notes")) else { Issue.record("\(k) was allowed"); continue }
    }
    guard case .ask = ActionGuard.press("cmd+q", focus: .init(bundleId: "com.apple.Notes")) else { Issue.record("cmd+q didn't ask"); return }
    #expect(ActionGuard.press("cmd+c", focus: .init(bundleId: "com.apple.Notes")) == .allow)
}

@Test func menus() {
    func v(_ path: [String], _ app: String = "com.apple.Notes") -> ActionGuard.Verdict { ActionGuard.menu(path: path, bundleId: app) }
    func asks(_ v: ActionGuard.Verdict) -> Bool { if case .ask = v { true } else { false } }
    func refuses(_ v: ActionGuard.Verdict) -> Bool { if case .refuse = v { true } else { false } }
    #expect(v(["File", "New Note"]) == .allow && v(["Format", "Bold"]) == .allow)
    #expect(asks(v(["File", "Move to Trash"])) && asks(v(["Edit", "Delete"])) && asks(v(["Message", "Send Again"], "com.apple.mail")))
    #expect(refuses(v(["Apple", "Force Quit…"])) && refuses(v(["\u{F8FF}", "Restart…"])) && refuses(v(["Notes", "Services", "New Terminal at Folder"])))
    #expect(refuses(v(["View", "Developer", "JavaScript Console"], "com.google.Chrome")) && refuses(v(["Develop", "Show Web Inspector"], "com.apple.Safari")))
    #expect(asks(v(["File", "Open With", "Script Editor"], "com.apple.finder")))
    #expect(refuses(v(["Shell", "New Window"], "com.apple.Terminal")) && refuses(v(["File", "Show"], "com.apple.keychainaccess")))
    #expect(refuses(v([])))
}

@Test func dragging() {
    func d(_ a: String, _ b: String, _ from: String = "com.apple.freeform", _ to: String = "com.apple.freeform") -> ActionGuard.Verdict { ActionGuard.drag(from: a, fromApp: from, to: b, toApp: to) }
    #expect(d("Circle", "Canvas") == .allow)
    for (a, b) in [("", "Canvas"), ("Circle", ""), ("Delete", "Canvas"), ("Circle", "Send")] { if case .ask = d(a, b) {} else { Issue.record("\(a) to \(b) didn't ask") } }
    if case .refuse = d("Elements", "Console", "com.google.Chrome", "com.google.Chrome") {} else { Issue.record("dev tools weren't refused") }
    if case .ask = d("notes.txt", "Trash", "com.apple.finder", "com.apple.dock") {} else { Issue.record("trash didn't ask") }
    if case .refuse = d("a.sh", "shell", "com.apple.finder", "com.apple.Terminal") {} else { Issue.record("terminal wasn't refused") }
}

// MARK: Several actions at once

@Test func stepsAreReadInOrder() throws {
    let s = try ScreenStep.parse([["do": "click", "number": 4], ["do": "type", "text": "Jev", "replace": true], ["do": "press", "keys": "return"], ["do": "scroll", "direction": "down"], ["do": "wait"]])
    #expect(s == [.click(number: 4, double: false, right: false), .type(text: "Jev", number: nil, replace: true), .press("return"), .scroll(down: true, amount: 5), .wait])
}

@Test func badStepsStopBeforeAnythingHappens() {
    for bad: [[String: Any]] in [[], [["do": "fly"]], [["do": "click"]], [["do": "press", "keys": "hyper+x"]], [["do": "type"]], Array(repeating: ["do": "wait"], count: 9)] {
        #expect(throws: (any Error).self) { try ScreenStep.parse(bad) }
    }
}

@Test func theScreenIsReadOnceItStopsChanging() async throws {
    actor Feed { var all = ["[1] a", "[2] a\n[3] b", "[4] a\n[5] b", "never"], reads = 0; func next() -> String { reads += 1; return all.removeFirst() } }
    let f = Feed()
    let got = try await Screen.settled(first: .zero, gap: .zero, most: 5) { await f.next() }
    #expect(got == "[4] a\n[5] b")           // same things as the read before, newest numbers
    #expect(await f.reads == 3)
}

// MARK: Doing it directly, without clicking

@Test func notesAreMadeDirectly() {
    let p = InstantParser(apps: ["Notes", "Safari"], front: nil)
    #expect(p.parse("Open Notes and make a new note that says Tether test") == .note("Tether test"))
    #expect(p.parse("make a note saying buy milk") == .note("buy milk"))
    #expect(p.parse("new note: call Mei at 5") == .note("call Mei at 5"))
    #expect(p.parse("make a note") == nil)                                  // about what?
}

@Test func searchesAreOpenedDirectly() {
    let p = InstantParser(apps: ["Notes", "Safari", "Google Chrome"], front: nil)
    #expect(p.parse("In Safari, search for the weather in Singapore") == .search("the weather in Singapore", app: "Safari"))
    #expect(p.parse("search for cheap flights to Bali") == .search("cheap flights to Bali", app: nil))
    #expect(p.parse("google best ramen near me") == .search("best ramen near me", app: nil))
    #expect(p.parse("search Chrome for laptops") == .search("laptops", app: "Google Chrome"))
    #expect(p.parse("search my email for invoices") == nil)                // not the web
}

@Test func aSearchBecomesAGoogleAddress() {
    #expect(InstantRunner.searchURL("the weather in Singapore").absoluteString == "https://www.google.com/search?q=the%20weather%20in%20Singapore")
    #expect(InstantRunner.searchURL("a&b=c").absoluteString == "https://www.google.com/search?q=a%26b%3Dc")
}

@Test func noteTextIsShownAsText() {
    #expect(InstantRunner.noteBody("<b>hi</b> & bye") == "&lt;b&gt;hi&lt;/b&gt; &amp; bye")
}

@Test func aMisheardHeyTetherDoesntStopAnInstantCommand() {
    let p = InstantParser(apps: ["Google Chrome", "Spotify"], front: nil)
    #expect(p.parse("Hey data open Google Chrome") == .openApp("Google Chrome"))
    #expect(p.parse("Hi Tyler, pause the music") == .media(.pause))
}

@Test func webLinksRequireKnownSchemes() {
    for scheme in ["invalid", "data:", "javascript:", "blob:", "file:", "unknown:"] {
        let link = WebThing(name: "Read", role: "link", scheme: scheme)
        guard case .refuse = WebGuard.click(link) else { Issue.record("Unexpected scheme permitted: \(scheme)"); continue }
    }
    for scheme in ["mailto:", "tel:"] {
        let link = WebThing(name: "Contact", role: "link", scheme: scheme)
        guard case .ask = WebGuard.click(link) else { Issue.record("Missing contact confirmation"); continue }
    }
}
