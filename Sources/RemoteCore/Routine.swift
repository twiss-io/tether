import Foundation

/// Something to do at set times, as if asked then.
public struct Routine: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String, ask: String
    /// 24-hour, local time.
    public var hour: Int, minute: Int
    /// 1 Sunday … 7 Saturday. Empty: every day.
    public var days: Set<Int>
    public var on: Bool
    public var lastRun: Date?
    /// The phone that set it up (nil: the Mac).
    public var owner: Data?
    public static let maxAsk = 200
    public init(id: UUID = UUID(), name: String, ask: String, hour: Int, minute: Int, days: Set<Int> = [], on: Bool = true, lastRun: Date? = nil) {
        self.id = id; self.name = name; self.ask = ask; self.hour = hour; self.minute = minute; self.days = days; self.on = on; self.lastRun = lastRun
    }

    public var when: String {
        let time = Calendar.current.date(from: DateComponents(hour: hour, minute: minute)).map { $0.formatted(date: .omitted, time: .shortened) } ?? "\(hour):\(minute)"
        if days.isEmpty || days.count == 7 { return "Every day at \(time)" }
        if days == [2, 3, 4, 5, 6] { return "Weekdays at \(time)" }
        if days == [1, 7] { return "Weekends at \(time)" }
        let names = Calendar.current.shortWeekdaySymbols
        return days.sorted().map { names[$0 - 1] }.joined(separator: ", ") + " at \(time)"
    }

    /// Its time today, if today is one of its days.
    public func due(on day: Date, _ cal: Calendar) -> Date? {
        guard on, days.isEmpty || days.contains(cal.component(.weekday, from: day)) else { return nil }
        return cal.date(bySettingHour: hour, minute: minute, second: 0, of: day)
    }
}
