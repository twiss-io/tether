import Foundation

public enum DeskRequest: Codable, Equatable, Sendable {
    case refresh
    case toggle(UUID, Bool)
    case create(AlertTrigger)
}

public enum AlertTrigger: String, Codable, Sendable, CaseIterable {
    case failed = "Coding job fails"
    case finished = "Coding job finishes"
    case battery = "Battery below 20%"
    case wake = "Mac wakes"
    case display = "Display connects"
}

public struct DeskRule: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let title, detail: String
    public let enabled: Bool
    public let lastFire: Date?
    public init(id: UUID, title: String, detail: String, enabled: Bool, lastFire: Date?) {
        self.id = id; self.title = title; self.detail = detail; self.enabled = enabled; self.lastFire = lastFire
    }
}

public struct DeskSnapshot: Codable, Equatable, Sendable {
    public let rules: [DeskRule]?
    public let problem: String?
    public let jobs: [UUID: Backend]
    public let waiting: [UUID]
    public init(rules: [DeskRule]?, problem: String?, jobs: [UUID: Backend], waiting: [UUID]) {
        self.rules = rules; self.problem = problem; self.jobs = jobs; self.waiting = waiting
    }
}
