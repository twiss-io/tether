import Foundation
import RemoteCore

/// Only the coordinator knows which unfinished jobs survived the current launch.
public struct AgentActivity {
    public enum Filter: String, CaseIterable, Sendable {
        case all = "All"
        case active = "Active"
        case approval = "Needs approval"
        case completed = "Completed"
        case issues = "Interrupted or failed"
    }

    public let jobs: [RequestCard]
    private let live: Set<UUID>

    public init(cards: [RequestCard], live: Set<UUID>) {
        self.live = live
        let coding = cards.reversed().filter { $0.backend != .mac }
        func priority(_ card: RequestCard) -> Int {
            guard card.isRunning, live.contains(card.id) else { return 2 }
            return card.question == nil ? 1 : 0
        }
        jobs = coding.sorted { priority($0) < priority($1) }
    }

    private func matches(_ job: RequestCard, _ filter: Filter) -> Bool {
        let active = job.isRunning && live.contains(job.id)
        switch filter {
        case .all: return true
        case .active: return active
        case .approval: return active && job.question != nil
        case .completed: return job.status == .done
        case .issues: return job.status == .failed || job.isRunning && !active
        }
    }

    public func count(_ filter: Filter) -> Int { jobs.filter { matches($0, filter) }.count }

    public func filtered(_ filter: Filter, query: String) -> [RequestCard] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return jobs.filter { job in
            guard matches(job, filter) else { return false }
            let name = job.backend == .codex ? "Codex" : "Claude Code"
            return term.isEmpty || [name, job.folder ?? "", job.text, job.answer ?? job.partial, job.from ?? "", job.question?.text ?? ""]
                .contains { $0.localizedCaseInsensitiveContains(term) }
        }
    }
}

extension ConversationStore {
    /// Coding transcripts stay on their originating devices. Respect Trash just like Chats.
    public func agentActivity(live: Set<UUID>) -> AgentActivity {
        AgentActivity(cards: cards.filter { !trashed(Self.chat(of: $0)) }, live: live)
    }
}

extension AgentActivity {
    public enum Period: String, CaseIterable, Sendable {
        case all = "All dates", today = "Today", week = "Last 7 days"
    }

    public struct Scope: Equatable, Sendable {
        public var folder: String?
        public var backend: Backend?
        public var period: Period = .all
        public var query = ""
        public init() {}
    }

    public struct Project: Identifiable, Sendable {
        public var id: String
        public var title: String
        public var total: Int
        public var active: Int
        public var approvals: Int
    }

    /// Project identity uses the full path. Show full paths when two projects share a name.
    public var projects: [Project] {
        let groups = Dictionary(grouping: jobs.compactMap { job in job.folder.map { ($0, job) } }, by: { $0.0 })
        let names = groups.keys.map { URL(fileURLWithPath: $0).lastPathComponent }
        let frequencies = Dictionary(grouping: names, by: { $0 }).mapValues(\.count)
        return groups.map { path, items in
            let name = URL(fileURLWithPath: path).lastPathComponent
            return Project(id: path, title: frequencies[name] == 1 ? name : path,
                           total: items.count, active: items.filter { matches($0.1, .active) }.count,
                           approvals: items.filter { matches($0.1, .approval) }.count)
        }.sorted {
            if $0.approvals != $1.approvals { return $0.approvals > $1.approvals }
            if $0.active != $1.active { return $0.active > $1.active }
            return $0.id.localizedStandardCompare($1.id) == .orderedAscending
        }
    }

    private init(ordered: [RequestCard], live: Set<UUID>) {
        self.jobs = ordered
        self.live = live
    }

    /// Apply dashboard controls before counting status totals. Keep live jobs visible
    /// across midnight, even when the selected period starts after the job began.
    public func scoped(_ scope: Scope, now: Date = Date(), calendar: Calendar = .current) -> AgentActivity {
        guard scope != Scope() else { return self }
        let today = calendar.startOfDay(for: now)
        let cutoff: Date
        switch scope.period {
        case .all: cutoff = .distantPast
        case .today: cutoff = today
        case .week: cutoff = calendar.date(byAdding: .day, value: -6, to: today) ?? today
        }
        let result = filtered(.all, query: scope.query).filter { job in
            (scope.folder == nil || scope.folder == job.folder)
            && (scope.backend == nil || scope.backend == job.backend)
            && (job.createdAt >= cutoff || matches(job, .active))
        }
        return AgentActivity(ordered: result, live: live)
    }
}
