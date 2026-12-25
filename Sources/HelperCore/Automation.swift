import Foundation

public enum AutomationTrigger: String, CaseIterable, Codable, Sendable {
    case morning = "Morning briefing"
    case evening = "Evening briefing"
    case lowBattery = "Battery below 20% on battery power"
    case wake = "Mac wakes"
    case display = "Display connects"
    case application = "App launches"
    case job = "Coding job finishes"
    case failure = "Coding job fails"
    case file = "File changes"
    case folder = "New file in folder"
    case page = "Text appears on a page"

    public var briefing: Bool { self == .morning || self == .evening }
    public var polled: Bool { [.file, .folder, .page].contains(self) }
}

public enum AutomationDays: String, CaseIterable, Codable, Sendable {
    case daily = "Every day", weekdays = "Weekdays", weekends = "Weekends"

    public func includes(_ date: Date, calendar: Calendar = .current) -> Bool {
        switch self {
        case .daily: true
        case .weekdays: !calendar.isDateInWeekend(date)
        case .weekends: calendar.isDateInWeekend(date)
        }
    }
}

public struct AutomationRule: Identifiable, Codable, Equatable, Sendable {
    public var id = UUID()
    public var trigger: AutomationTrigger
    public var source = ""
    public var phrase = ""
    public var openApp: String?
    // Optional fields keep existing single-app JSON rules readable.
    public var name: String?
    public var days: AutomationDays?
    public var notify: Bool?
    public var briefingAction: AutomationTrigger?
    private var moreApps: [String]?
    public static let appLimit = 4
    public var apps: [String] {
        get { [openApp].compactMap { $0 } + (moreApps ?? []) }
        set {
            openApp = newValue.first
            moreApps = newValue.count > 1 ? Array(newValue.dropFirst()) : nil
        }
    }
    public var sendsAlert: Bool { notify ?? true }
    public var digest: AutomationTrigger? { trigger.briefing ? trigger : briefingAction }
    public var minuteOfDay: Int
    public var enabled = true
    public var lastFire: Date?

    public init(trigger: AutomationTrigger) {
        self.trigger = trigger
        minuteOfDay = trigger == .evening ? 18 * 60 : 8 * 60 + 30
    }

    public var pageURL: URL? {
        guard let u = URL(string: source), u.scheme?.lowercased() == "https", u.host?.isEmpty == false,
              u.user == nil, u.password == nil, u.query == nil, u.fragment == nil else { return nil }
        return u
    }

    public var hasAction: Bool { sendsAlert || digest != nil || !apps.isEmpty }

    public var isValid: Bool {
        guard hasAction, (name?.count ?? 0) <= 64,
              briefingAction == nil || (!trigger.briefing && briefingAction?.briefing == true),
              apps.count <= Self.appLimit, apps.isEmpty || !trigger.briefing,
              apps.allSatisfy({ $0.hasPrefix("/") && $0.hasSuffix(".app") }) else { return false }
        let targets = apps.map { URL(fileURLWithPath: $0).standardizedFileURL.path.lowercased() }
        guard Set(targets).count == targets.count else { return false }
        switch trigger {
        case .page: return pageURL != nil && !phrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .application: return source.hasPrefix("/") && source.hasSuffix(".app") && !targets.contains(URL(fileURLWithPath: source).standardizedFileURL.path.lowercased())
        case .file, .folder: return source.hasPrefix("/")
        case .morning, .evening: return (0..<1440).contains(minuteOfDay)
        default: return true
        }
    }

    public func due(_ now: Date, _ calendar: Calendar = .current) -> Bool {
        guard enabled, trigger.briefing, isValid, (days ?? .daily).includes(now, calendar: calendar),
              let start = calendar.date(bySettingHour: minuteOfDay / 60, minute: minuteOfDay % 60, second: 0, of: now)
        else { return false }
        return start <= now && now.timeIntervalSince(start) < 3600 && (lastFire ?? .distantPast) < start
    }
}

/// Baselines stay in memory. Restarting, editing or leaving private mode
/// re-establishes the baseline without announcing old results.
public struct MonitorState: Sendable {
    public private(set) var lastCheck: Date?
    private var previous: String?
    private var names: Set<String>?

    public init() {}

    public mutating func sample(_ value: String, at now: Date, requiring match: String? = nil) -> Bool {
        defer { previous = value; lastCheck = now }
        guard let previous, previous != value else { return false }
        return match == nil || match == value
    }

    public mutating func battery(available: Int, capacity: Int, charging: Bool, at now: Date) -> Bool {
        guard available >= 0, capacity > 0 else { return false }
        let low = !charging && Double(available) / Double(capacity) < 0.2
        return sample(low ? "low" : "normal", at: now, requiring: "low")
    }

    public mutating func observeNames(_ current: Set<String>, at now: Date) -> Bool {
        defer { names = current; lastCheck = now }
        guard let names else { return false }
        return !current.isSubset(of: names)
    }
}

public final class AutomationStore: Sendable {
    private let file: JSONFile<AutomationRule>
    public init(url: URL) { file = JSONFile(url: url) }
    public var all: [AutomationRule] { file.load().filter(\.isValid) }
    public func save(_ rules: [AutomationRule]) throws {
        guard rules.count <= 40, rules.allSatisfy(\.isValid), Set(rules.map(\.id)).count == rules.count else {
            throw CocoaError(.fileWriteUnknown)
        }
        try file.save(rules)
    }
}

extension AutomationRule {
    /// Spoken input can create a silent alert. A specific app to launch or a
    /// page to contact must be selected explicitly in the editor.
    public static func spoken(_ normalized: String, downloads: URL) -> Self? {
        switch normalized {
        case "watch my downloads", "watch my downloads folder", "tell me when a download finishes":
            var rule = Self(trigger: .folder)
            rule.source = downloads.path
            return rule
        case "tell me when a coding job finishes", "notify me when a coding job finishes":
            return Self(trigger: .job)
        case "tell me when a coding job fails", "tell me when a build fails":
            return Self(trigger: .failure)
        case "tell me when my battery is low", "notify me when my battery is low":
            return Self(trigger: .lowBattery)
        case "tell me when a display connects":
            return Self(trigger: .display)
        case "schedule my morning briefing", "schedule a morning briefing":
            return Self(trigger: .morning)
        case "schedule my evening briefing", "schedule an evening briefing":
            return Self(trigger: .evening)
        default: return nil
        }
    }
}
