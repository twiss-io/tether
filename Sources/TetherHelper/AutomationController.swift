import AppKit
import IOKit.ps
import EventKit
import HelperCore
import RemoteClient
import RemoteCore
import UserNotifications

/// Fixed, user-selected actions only. Page content, filenames and titles never
/// become commands, enter a conversation, or reach a model.
@MainActor @Observable
final class AutomationController {
    @ObservationIgnored private unowned let model: MacModel
    @ObservationIgnored private let store = AutomationStore(url: HelperPaths.support.appendingPathComponent("automations.json"))
    @ObservationIgnored private var listeners: [Task<Void, Never>] = []
    @ObservationIgnored private var checks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var baselines: [UUID: MonitorState] = [:]
    @ObservationIgnored private var previousJobs: Set<UUID> = []
    @ObservationIgnored private var displays = 0
    private(set) var rules: [AutomationRule] = []
    private(set) var results: [UUID: String] = [:]
    private(set) var next: [UUID: Date] = [:]
    private(set) var briefing = ""
    private(set) var paused = true
    var problem: String?

    init(model: MacModel) {
        self.model = model
        rules = store.all
    }

    func start() {
        guard listeners.isEmpty, !model.runtime.privateMode else { return }
        paused = false
        displays = NSScreen.screens.count
        previousJobs = completedJobs()
        let center = NSWorkspace.shared.notificationCenter
        listeners = [
            Task { [weak self] in
                for await _ in center.notifications(named: NSWorkspace.didWakeNotification) {
                    self?.signal(.wake)
                }
            },
            Task { [weak self] in
                let launches = center.notifications(named: NSWorkspace.didLaunchApplicationNotification)
                    .compactMap { ($0.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleURL?.path }
                for await path in launches { self?.signal(.application, path: path) }
            },
            Task { [weak self] in
                for await _ in NotificationCenter.default.notifications(named: NSApplication.didChangeScreenParametersNotification) {
                    guard let self else { break }
                    let count = NSScreen.screens.count
                    if count > self.displays { self.signal(.display) }
                    self.displays = count
                }
            },
            Task { [weak self] in
                while !Task.isCancelled {
                    self?.tick()
                    try? await Task.sleep(for: .seconds(15))
                }
            }
        ]
    }

    func stop() {
        paused = true
        for task in listeners { task.cancel() }
        listeners = []
        checks.values.forEach { $0.cancel() }
        checks = [:]
        results = [:]
        next = [:]
        baselines = [:]
        briefing = ""
    }

    private func persist(_ updated: [AutomationRule]) -> Bool {
        do {
            try store.save(updated)
            rules = updated
            problem = nil
            return true
        } catch {
            problem = "Couldn’t save automations. Check your storage and the 40 rule limit."
            return false
        }
    }

    @discardableResult func update(_ rule: AutomationRule, remove: Bool = false) -> Bool {
        guard !paused, !model.runtime.privateMode else { return false }
        var changed = rules.filter { $0.id != rule.id }
        if !remove { changed.append(rule) }
        guard persist(changed) else { return false }
        checks.removeValue(forKey: rule.id)?.cancel()
        baselines[rule.id] = nil
        results[rule.id] = nil
        next[rule.id] = nil
        if !listeners.isEmpty { tick() }
        return true
    }

    private func completedJobs() -> Set<UUID> {
        Set(model.store.cards.filter { $0.backend != .mac && !$0.isRunning }.map(\.id))
    }

    private func tick() {
        guard !model.runtime.privateMode else { return }
        let now = Date()
        let current = completedJobs()
        let finished = current.subtracting(previousJobs)
        previousJobs = current
        if !finished.isEmpty {
            signal(.job)
            if model.store.cards.contains(where: { finished.contains($0.id) && $0.status == .failed }) { signal(.failure) }
        }
        for rule in rules where rule.enabled {
            if rule.trigger == .lowBattery { checkBattery(rule, at: now) }
            if rule.due(now) { fire(rule) }
            if rule.trigger.polled && (next[rule.id] ?? .distantPast) <= now { check(rule) }
        }
    }

    private func checkBattery(_ rule: AutomationRule, at now: Date) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let devices = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return }
        for device in devices {
            guard let details = IOPSGetPowerSourceDescription(info, device)?.takeUnretainedValue() as? [String: Any],
                  details[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = details[kIOPSCurrentCapacityKey] as? Int,
                  let capacity = details[kIOPSMaxCapacityKey] as? Int else { continue }
            let battery = details[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue
            if baselines[rule.id, default: MonitorState()].battery(available: current, capacity: capacity, charging: !battery, at: now) {
                fire(rule)
            }
            return
        }
        results[rule.id] = "No internal battery available"
    }

    private func signal(_ trigger: AutomationTrigger, path: String? = nil) {
        guard !listeners.isEmpty, !model.runtime.privateMode else { return }
        for rule in rules where rule.enabled && rule.trigger == trigger && (path == nil || rule.source == path) {
            fire(rule)
        }
    }

    private func fire(_ rule: AutomationRule) {
        let now = Date()
        guard !paused, !model.runtime.privateMode, rule.enabled, (rule.days ?? .daily).includes(now),
              let i = rules.firstIndex(of: rule) else { return }
        var updated = rules
        updated[i].lastFire = now
        guard persist(updated) else { return }
        if let digest = rule.digest { makeBriefing(digest) }
        if !rule.apps.isEmpty { launchNext(updated[i], index: 0) }
        guard rule.sendsAlert else { return }
        let notification = UNMutableNotificationContent()
        notification.title = rule.trigger.rawValue
        notification.body = rule.digest != nil ? "Your briefing is ready in Tether." : "Open Automations in Tether for details."
        UNUserNotificationCenter.current().add(.init(identifier: rule.id.uuidString, content: notification, trigger: nil))
    }

    // Recheck the saved snapshot between launches so a pause, edit or
    // deletion cancels the remainder. Stop the chain on the first error.
    private func launchNext(_ rule: AutomationRule, index: Int) {
        guard !paused, !model.runtime.privateMode, rules.contains(rule),
              rule.apps.indices.contains(index) else { return }
        let path = rule.apps[index]
        let url = URL(fileURLWithPath: path)
        guard NSWorkspace.shared.isFilePackage(atPath: path), Bundle(url: url)?.executableURL != nil else {
            problem = "Select \(url.lastPathComponent) again. It appears to have moved."
            return
        }
        NSWorkspace.shared.openApplication(at: url, configuration: .init()) { [weak self] _, error in
            Task { @MainActor in
                if error != nil { self?.problem = "Couldn’t open \(url.lastPathComponent)." }
                else { self?.launchNext(rule, index: index + 1) }
            }
        }
    }

    private func check(_ rule: AutomationRule) {
        let id = rule.id
        guard checks[id] == nil else { return }
        checks[id] = Task { [weak self] in
            let result = await MonitorReader.sample(rule)
            guard let self, !Task.isCancelled else { return }
            self.checks[id] = nil
            guard !self.model.runtime.privateMode, self.rules.contains(rule) else { return }
            let now = Date()
            var state = self.baselines[id] ?? MonitorState()
            let changed: Bool
            let label: String
            switch result {
            case .page(let found):
                label = found ? "Text present" : "Text absent"
                changed = state.sample(label, at: now, requiring: "Text present")
            case .file(let stamp):
                changed = state.sample(stamp, at: now)
                label = changed ? "File changed" : "File available"
            case .folder(let names):
                changed = state.observeNames(names, at: now)
                label = changed ? "New files" : "Watching folder"
            case .failed(let message):
                label = message
                changed = false
            }
            self.baselines[id] = state
            self.results[id] = label + " · " + now.formatted(date: .omitted, time: .standard)
            self.next[id] = now.addingTimeInterval(rule.trigger == .page ? 300 : 15)
            if changed { self.fire(rule) }
        }
    }

    func voice(_ text: String) -> String? {
        guard !model.runtime.privateMode else { return nil }
        let words = VoiceWords.words(text).joined(separator: " ")
        if let rule = AutomationRule.spoken(words, downloads: URL.downloadsDirectory) {
            if rules.contains(where: { $0.trigger == rule.trigger && $0.source == rule.source && $0.enabled }) {
                return "That automation is already on."
            }
            update(rule)
            if let problem { return problem }
            MacModel.askForNotifications()
            if rule.trigger.briefing {
                return "\(rule.trigger.rawValue) scheduled daily at \(rule.time.formatted(date: .omitted, time: .shortened))."
            }
            return "Watching for this event — \(rule.trigger.rawValue). Manage alerts in Automations."
        }
        switch words {
        case "morning briefing", "show my morning briefing": return makeBriefing(.morning)
        case "evening briefing", "show my evening briefing": return makeBriefing(.evening)
        case "show my briefing", "my briefing":
            return makeBriefing(Calendar.current.component(.hour, from: Date()) < 16 ? .morning : .evening)
        default: return nil
        }
    }

    @discardableResult func makeBriefing(_ trigger: AutomationTrigger) -> String {
        guard !model.runtime.privateMode else { return "" }
        let cal = Calendar.current
        let now = Date()
        let day = cal.date(byAdding: .day, value: trigger == .evening ? 1 : 0, to: cal.startOfDay(for: now)) ?? now
        let jobs = model.store.cards.filter { $0.backend != .mac }
        let since = trigger == .evening ? cal.startOfDay(for: now) : now.addingTimeInterval(-43_200)
        let recent = jobs.filter { $0.createdAt >= since }
        var lines = [day.formatted(.dateTime.weekday(.wide).day().month()),
                     "\(jobs.filter(\.isRunning).count) coding jobs running · \(recent.filter { $0.status == .done }.count) successful and \(recent.filter { $0.status == .failed }.count) failed among jobs started since \(since.formatted(date: .abbreviated, time: .shortened))."]
        if EKEventStore.authorizationStatus(for: .event) == .fullAccess, let end = cal.date(byAdding: .day, value: 1, to: day) {
            let events = EKEventStore()
            let upcoming = events.events(matching: events.predicateForEvents(withStart: max(day, now), end: end, calendars: nil))
                .sorted { $0.startDate < $1.startDate }
            lines.append("\(upcoming.count) calendar events")
            for e in upcoming.prefix(5) {
                lines.append((e.isAllDay ? "All day" : e.startDate.formatted(date: .omitted, time: .shortened)) + " · " + (e.title ?? "Event"))
            }
        } else { lines.append("Calendar access is off.") }
        let routines = model.runtime.routines.all.compactMap { r -> (Date, String)? in
            guard let time = r.due(on: day, cal), time > now else { return nil }
            return (time, r.name)
        }.sorted { $0.0 < $1.0 }
        lines.append("\(routines.count) upcoming routines")
        lines += routines.prefix(4).map { $0.0.formatted(date: .omitted, time: .shortened) + " · " + $0.1 }
        briefing = lines.joined(separator: "\n")
        return briefing
    }
}

private enum MonitorReader: Sendable {
    case file(String), folder(Set<String>), page(Bool), failed(String)

    /// Sample only user-selected locations. No hidden files or unfinished downloads.
    nonisolated static func sample(_ rule: AutomationRule) async -> MonitorReader {
        do {
            switch rule.trigger {
            case .page:
                guard let url = rule.pageURL else { return .failed("Check URL") }
                let config = URLSessionConfiguration.ephemeral
                config.httpShouldSetCookies = false
                config.urlCredentialStorage = nil
                config.timeoutIntervalForResource = 20
                let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
                defer { session.invalidateAndCancel() }
                let (stream, response) = try await session.bytes(from: url)
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                      http.mimeType?.hasPrefix("text/") == true else { return .failed("Expected a public text page without redirects") }
                var body = Data()
                for try await byte in stream {
                    if body.count >= 1_000_000 { return .failed("Page over 1 MB") }
                    body.append(byte)
                }
                guard let text = String(data: body, encoding: .utf8) else { return .failed("Page must be UTF-8") }
                return .page(text.localizedCaseInsensitiveContains(rule.phrase))
            case .file:
                let attrs = try FileManager.default.attributesOfItem(atPath: rule.source)
                guard attrs[.type] as? FileAttributeType == .typeRegular,
                      let changed = attrs[.modificationDate] as? Date else { return .failed("Choose a regular file") }
                return .file("\(changed.timeIntervalSince1970)-\(attrs[.size] ?? 0)")
            case .folder:
                let urls = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: rule.source),
                                                                        includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
                let ignored = ["download", "crdownload", "part", "tmp"]
                return .folder(Set(urls.filter { !ignored.contains($0.pathExtension.lowercased()) }.map(\.lastPathComponent)))
            default: return .failed("Invalid monitor")
            }
        } catch { return .failed(error.localizedDescription) }
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

extension AutomationController {
    func snapshot(_ request: DeskRequest, allowed: Bool, cards: [RequestCard]) -> DeskSnapshot {
        var error: String?
        if allowed {
            switch request {
            case .refresh: break
            case .toggle(let id, let enabled):
                if var rule = rules.first(where: { $0.id == id }) {
                    rule.enabled = enabled
                    if !update(rule) { error = problem ?? "Automations paused." }
                } else { error = "This rule no longer exists." }
            case .create(let choice):
                let trigger: AutomationTrigger = switch choice {
                case .failed: .failure
                case .finished: .job
                case .battery: .lowBattery
                case .wake: .wake
                case .display: .display
                }
                if rules.contains(where: { $0.trigger == trigger && $0.sendsAlert && $0.apps.isEmpty && $0.digest == nil && ($0.days ?? .daily) == .daily }) {
                    error = "An alert already exists for this event."
                } else if !update(AutomationRule(trigger: trigger)) {
                    error = problem ?? "Couldn’t add the rule."
                }
            }
        }
        let summaries = allowed ? rules.map { rule in
            var actions = [String]()
            if rule.sendsAlert { actions.append("Notify on Mac") }
            if rule.digest != nil { actions.append("Briefing") }
            actions += rule.apps.map { "Open " + URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }
            let time = rule.trigger.briefing ? String(format: " %02d:%02d", rule.minuteOfDay / 60, rule.minuteOfDay % 60) : ""
            let detail = [rule.trigger.rawValue + time, (rule.days ?? .daily).rawValue, actions.joined(separator: " → ")]
            return DeskRule(id: rule.id, title: rule.name ?? rule.trigger.rawValue, detail: detail.dropFirst(rule.name == nil && time.isEmpty ? 1 : 0).joined(separator: " · "), enabled: rule.enabled, lastFire: rule.lastFire)
        } : nil
        var jobs = [UUID: Backend]()
        var waiting = [UUID]()
        for card in cards where card.isRunning {
            jobs[card.id] = card.backend
            if card.question != nil { waiting.append(card.id) }
        }
        return DeskSnapshot(rules: summaries, problem: error, jobs: jobs, waiting: waiting)
    }
}
