import EventKit

public enum Calendars {
    private static func store() async throws -> EKEventStore {
        let s = EKEventStore()
        guard (try? await s.requestFullAccessToEvents()) == true else { throw ToolError("Tether can't see your calendar. On the Mac, open Tether's Permissions and allow Calendar.") }
        return s
    }

    public static func range(_ d: InstantCommand.Days, now: Date = Date(), calendar cal: Calendar = .current) -> DateInterval {
        let today = cal.startOfDay(for: now)
        func day(_ n: Int) -> Date { cal.date(byAdding: .day, value: n, to: today)! }
        switch d {
        case .today: return DateInterval(start: today, end: day(1))
        case .tomorrow: return DateInterval(start: day(1), end: day(2))
        case .thisWeek: return DateInterval(start: today, end: cal.dateInterval(of: .weekOfYear, for: now)!.end)
        case .nextWeek: return cal.dateInterval(of: .weekOfYear, for: cal.date(byAdding: .day, value: 7, to: now)!)!
        }
    }

    public static func list(_ i: DateInterval, ids: Bool = false) async throws -> String {
        let s = try await store()
        let events = s.events(matching: s.predicateForEvents(withStart: i.start, end: i.end, calendars: nil)).sorted { $0.startDate < $1.startDate }
        guard !events.isEmpty else { return "Nothing on your calendar." }
        let manyDays = i.duration > 90_000
        var lines: [String] = [], lastDay = ""
        for e in events.prefix(100) {
            let day = e.startDate.formatted(.dateTime.weekday(.wide).day().month())
            if manyDays, day != lastDay { lines.append((lines.isEmpty ? "" : "\n") + "**\(day)**"); lastDay = day }
            let time = e.isAllDay ? "All day" : "\(e.startDate.formatted(date: .omitted, time: .shortened)) to \(e.endDate.formatted(date: .omitted, time: .shortened))"
            lines.append("\(time): \(e.title ?? "Untitled")" + (e.location.flatMap { $0.isEmpty ? nil : ", \($0.split(separator: "\n")[0])" } ?? "")
                         + (ids ? "  [id \(e.eventIdentifier ?? "")|\(Int(e.startDate.timeIntervalSince1970))]" : ""))
        }
        return lines.joined(separator: "\n")
    }

    static func date(_ s: String) throws -> Date {
        let f = ISO8601DateFormatter()
        if let d = f.date(from: s) { return d }
        let l = DateFormatter(); l.locale = Locale(identifier: "en_US_POSIX")
        for fmt in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd"] { l.dateFormat = fmt; if let d = l.date(from: s) { return d } }
        throw ToolError("“\(s)” isn't a date. Use 2026-12-31T15:00.")
    }

    public static func add(title: String, start: String, end: String?, location: String?) async throws -> String {
        let s = try await store()
        guard let c = s.defaultCalendarForNewEvents else { throw ToolError("There's no calendar to add to.") }
        let e = EKEvent(eventStore: s)
        e.title = title; e.startDate = try date(start); e.endDate = try end.map(date) ?? e.startDate.addingTimeInterval(3600)
        e.location = location; e.calendar = c
        guard e.endDate > e.startDate else { throw ToolError("The event ends before it starts.") }
        try s.save(e, span: .thisEvent)
        return "Added \(title), \(e.startDate.formatted(date: .abbreviated, time: .shortened))."
    }

    /// `id` as `list(ids:)` gave it. Only that one occurrence changes.
    public static func describe(_ id: String) async throws -> String {
        let e = try find(id, in: try await store())
        return "\(e.title ?? "Untitled"), \(e.startDate.formatted(date: .abbreviated, time: .shortened))" + (e.hasAttendees ? " (other people are invited)" : "")
    }

    public static func change(_ id: String, start: String?, end: String?, delete: Bool) async throws -> String {
        let s = try await store()
        let e = try find(id, in: s)
        let name = e.title ?? "Untitled"
        if delete { try s.remove(e, span: .thisEvent); return "Deleted \(name)." }
        let length = e.endDate.timeIntervalSince(e.startDate)
        e.startDate = try start.map(date) ?? e.startDate
        e.endDate = try end.map(date) ?? e.startDate.addingTimeInterval(length)
        try s.save(e, span: .thisEvent)
        return "Moved \(name) to \(e.startDate.formatted(date: .abbreviated, time: .shortened))."
    }

    private static func find(_ id: String, in s: EKEventStore) throws -> EKEvent {
        let p = id.split(separator: "|")
        guard p.count == 2, let at = TimeInterval(p[1]) else { throw ToolError("That isn't an event id. List the events first.") }
        let d = Date(timeIntervalSince1970: at)
        guard let e = s.events(matching: s.predicateForEvents(withStart: d.addingTimeInterval(-60), end: d.addingTimeInterval(90_000), calendars: nil))
            .first(where: { $0.eventIdentifier == String(p[0]) && Int($0.startDate.timeIntervalSince1970) == Int(at) }) else { throw ToolError("That event isn't there any more.") }
        return e
    }
}

extension Calendars {
    public static func interval(_ from: String, _ to: String) throws -> DateInterval {
        let a = try date(from), b = try date(to)
        guard b >= a else { throw ToolError("“to” is before “from”.") }
        // A bare end date means all of that day; and never more than about a year.
        return DateInterval(start: a, end: min(to.count == 10 ? b.addingTimeInterval(86_400) : max(b, a.addingTimeInterval(60)), a.addingTimeInterval(370 * 86_400)))
    }
}
