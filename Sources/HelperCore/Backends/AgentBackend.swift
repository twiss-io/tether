import Foundation
import RemoteCore

public struct AgentRequest: Sendable {
    public var id: UUID
    public var text: String
    public var folder: URL?
    public var resumeToken: String?
    public var handoffContext: String? = nil
    /// Who asked: a phone's key, or the Mac itself.
    public var owner: Data?
    /// Nobody asked just now (a routine): nothing is kept or set up without asking.
    public var unattended = false
    /// Said out loud: questions are asked out loud too, not with buttons.
    public var spoken = false
    public init(id: UUID, text: String, folder: URL?, resumeToken: String?, owner: Data? = nil) {
        self.id = id; self.text = text; self.folder = folder; self.resumeToken = resumeToken; self.owner = owner
    }
}

public enum AgentEvent: Sendable, Equatable {
    case step(String)
    case partial(String)
    case question(id: String, kind: QuestionKind, text: String, detail: String?, options: [String])
    case questionClosed(id: String, outcome: String)
    case sessionToken(String)
    /// How it was done, and what it cost (nil: not known).
    case usage(how: String, costUSD: Double?)
    case finished(text: String, status: RequestStatus)
}

/// Something on the Mac that carries out requests, several at once.
public protocol AgentBackend: Sendable {
    var kind: Backend { get }
    func isAvailable() async -> Bool
    func run(_ request: AgentRequest) -> AsyncThrowingStream<AgentEvent, Error>
    func answer(id: UUID, questionId: String, value: String) async
    func cancel(id: UUID) async
    /// Someone is about to ask something (`resumeToken`: in this conversation), so whatever is slow to start can start now.
    func prepare(resumeToken: String?) async
}

extension AgentBackend {
    public func prepare(resumeToken: String?) async {}
}
