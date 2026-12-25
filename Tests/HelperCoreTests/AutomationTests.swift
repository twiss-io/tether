import Foundation
import Testing
@testable import HelperCore

@Test func automationFirstObservationNeverFires() {
    var state = MonitorState()
    #expect(state.sample("missing", at: .distantPast) == false)
    #expect(state.sample("matches", at: .now) == true)
    #expect(state.sample("matches", at: .now) == false)
    #expect(state.sample("missing", at: .now, requiring: "matches") == false)
    #expect(state.sample("matches", at: .now, requiring: "matches") == true)
    state = MonitorState()
    #expect(state.sample("matches", at: .now) == false)
}

@Test func automationScheduleIsLocalAndNeverReplaysMissedDays() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "Asia/Singapore"))
    let start = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 8, minute: 30)))
    var plan = AutomationRule(trigger: .morning)
    plan.minuteOfDay = 510
    #expect(!plan.due(start.addingTimeInterval(-1), calendar))
    #expect(plan.due(start, calendar))
    #expect(!plan.due(start.addingTimeInterval(3_600), calendar))
    plan.lastFire = start
    #expect(!plan.due(start.addingTimeInterval(90), calendar))
    #expect(plan.due(start.addingTimeInterval(86_400), calendar))
    plan.enabled = false
    #expect(!plan.due(start.addingTimeInterval(86_400), calendar))
}

@Test func automationMonitorBoundaries() throws {
    var plan = AutomationRule(trigger: .page)
    plan.phrase = "available"
    for invalid in ["file:///etc/passwd", "http://example.org", "https://user:pass@example.org", "https://example.org/?token=private"] {
        plan.source = invalid
        #expect(!plan.isValid)
    }
    plan.source = "https://example.org/availability"
    #expect(plan.isValid)
    let store = AutomationStore(url: tempFile("monitors"))
    try store.save([plan])
    #expect(store.all == [plan])
    plan.phrase = " "
    #expect(!plan.isValid)
}

@Test func automationMonitorsNewFilesOnly() {
    var state = MonitorState()
    #expect(state.observeNames(["a", "b"], at: .now) == false)
    #expect(state.observeNames(["a"], at: .now) == false)
    #expect(state.observeNames(["a", "b"], at: .now) == true)
    #expect(state.observeNames(["a", "b"], at: .now) == false)
}

@Test func automationVoiceIntentsRequireFullPhrases() {
    let downloads = URL(fileURLWithPath: "/tmp/Downloads")
    #expect(AutomationRule.spoken("watch my downloads", downloads: downloads)?.source == downloads.path)
    #expect(AutomationRule.spoken("tell me when a build fails", downloads: downloads)?.trigger == .failure)
    #expect(AutomationRule.spoken("schedule my evening briefing", downloads: downloads)?.minuteOfDay == 1080)
    #expect(AutomationRule.spoken("do not watch my downloads", downloads: downloads) == nil)
    #expect(AutomationRule.spoken("watch my downloads and open them", downloads: downloads) == nil)
}

@Test func automationOnlyFiresAtLowBatteryCrossing() {
    var state = MonitorState()
    #expect(state.battery(available: 22, capacity: 100, charging: false, at: .now) == false)
    #expect(state.battery(available: 18, capacity: 100, charging: false, at: .now) == true)
    #expect(state.battery(available: 17, capacity: 100, charging: false, at: .now) == false)
    #expect(state.battery(available: 17, capacity: 100, charging: true, at: .now) == false)
}

@Test func automationLegacyRuleStillOpensItsApp() throws {
    let input = #"{"id":"bc79cb99-4b0e-42e8-a463-4d81248ad517","trigger":"Mac wakes","source":"","phrase":"","openApp":"/Applications/Notes.app","minuteOfDay":510,"enabled":true}"#
    let old = try JSONDecoder().decode(AutomationRule.self, from: Data(input.utf8))
    #expect(old.apps == ["/Applications/Notes.app"])
    #expect(old.sendsAlert)
    #expect(old.isValid)
}

@Test func automationBuilderPreservesOrderAndGuardsActions() throws {
    var rule = AutomationRule(trigger: .application)
    rule.source = "/Applications/Notes.app"
    rule.notify = false
    #expect(!rule.isValid)
    rule.apps = ["/Applications/Safari.app", "/Applications/Mail.app"]
    rule.apps.swapAt(0, 1)
    #expect(rule.openApp == "/Applications/Mail.app")
    rule.name = "Focus"
    rule.days = .weekdays
    rule.briefingAction = .morning
    let store = AutomationStore(url: tempFile("automationBuilder"))
    try store.save([rule])
    #expect(store.all == [rule])
    rule.apps.append(rule.source)
    #expect(!rule.isValid)
    rule.apps = ["/Applications/Mail.app", "/Applications/mail.app"]
    #expect(!rule.isValid)
    rule.apps = ["/Applications/Notes.txt"]
    #expect(!rule.isValid)
    rule.apps = (0...AutomationRule.appLimit).map { "/Applications/App\($0).app" }
    #expect(!rule.isValid)
    rule.apps = []
    #expect(rule.isValid)
    rule.briefingAction = .wake
    #expect(!rule.isValid)
}

@Test func automationBuilderFiltersScheduledDays() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.locale = Locale(identifier: "en_SG")
    calendar.timeZone = try #require(TimeZone(identifier: "Asia/Singapore"))
    let monday = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 8, minute: 30)))
    let sunday = monday.addingTimeInterval(-86400)
    var rule = AutomationRule(trigger: .morning)
    rule.days = .weekdays
    #expect(rule.due(monday, calendar))
    #expect(!rule.due(sunday, calendar))
    rule.days = .weekends
    #expect(rule.due(sunday, calendar))
    #expect(!rule.due(monday, calendar))
    rule.apps = ["/Applications/Mail.app"]
    #expect(!rule.isValid)
}
