import Foundation
import CoreGraphics

/// Which agent on the Mac handles a request.
public enum Backend: String, Codable, Sendable, CaseIterable {
    /// The Mac itself. (Its old name on the wire, so saved chats still open.)
    case mac = "atticus"
    case claudeCode, codex
}

public enum RequestStatus: String, Codable, Sendable {
    case done, failed, cancelled
}

public enum QuestionKind: String, Codable, Sendable {
    case confirm, pick
}

public struct DisplayInfo: Codable, Sendable, Equatable, Identifiable {
    public var id: UInt32
    public var name: String
    /// Global coordinates in points (origin may be negative for displays left of or above the main one).
    public var frame: CGRect
    public var scale: Double
    public var isMain: Bool

    public init(id: UInt32, name: String, frame: CGRect, scale: Double, isMain: Bool) {
        self.id = id; self.name = name; self.frame = frame; self.scale = scale; self.isMain = isMain
    }
}

public struct HelperStatus: Codable, Sendable, Equatable {
    public var macName: String
    /// Everyday requests can run.
    public var macReady: Bool
    public var availableBackends: [Backend]
    public var folders: [String]
    public var busyRequestId: UUID?
    /// Every request in progress.
    public var runningIds: [UUID]?
    public var displays: [DisplayInfo]
    public var viewing: Bool
    public var controlling: Bool
    /// The person at the Mac stopped screen sharing for this phone; only an explicit request from the phone restarts it.
    public var screenStoppedByMac: Bool
    /// Why everyday requests can't run right now, in words for the phone (nil when they can).
    public var problem: String?
    /// Who's thinking, who could be, and what the other AI is called.
    public var brain: Brain?
    public var brains: [Brain]?
    public var otherName: String?
    /// The Mac's relay (`wss://…`), so a paired phone can still reach it away from home.
    public var relay: String?

    enum CodingKeys: String, CodingKey {
        case macName, availableBackends, folders, busyRequestId, runningIds, displays, viewing, controlling, screenStoppedByMac, brain, brains, otherName, relay
        case macReady = "atticusInstalled", problem = "atticusProblem"      // names older versions know
    }

    public init(macName: String, macReady: Bool, availableBackends: [Backend], folders: [String], busyRequestId: UUID?, displays: [DisplayInfo],
                viewing: Bool, controlling: Bool, screenStoppedByMac: Bool = false, problem: String? = nil, brain: Brain? = nil, brains: [Brain]? = nil, otherName: String? = nil, relay: String? = nil) {
        self.relay = relay
        self.brain = brain; self.brains = brains; self.otherName = otherName
        self.screenStoppedByMac = screenStoppedByMac
        self.problem = problem
        self.macName = macName; self.macReady = macReady; self.availableBackends = availableBackends
        self.folders = folders; self.busyRequestId = busyRequestId; self.displays = displays
        self.viewing = viewing; self.controlling = controlling
    }
}

public struct UsageEntry: Codable, Sendable, Equatable {
    public static let instant = "Instant"
    public var at: Date, text: String, backend: Backend
    /// "Instant", "Claude", "Claude Code"…
    public var how: String
    public var status: RequestStatus, seconds: Double, costUSD: Double?, steps: Int
    public init(at: Date, text: String, backend: Backend, how: String, status: RequestStatus, seconds: Double, costUSD: Double?, steps: Int) {
        self.at = at; self.text = text; self.backend = backend; self.how = how; self.status = status; self.seconds = seconds; self.costUSD = costUSD; self.steps = steps
    }
}

/// The last 7 days.
public struct UsageReport: Codable, Sendable, Equatable {
    public var requests: Int, worked: Int, failed: Int, instant: Int
    /// What Claude says the work would cost at its pay-as-you-go prices. On a Claude plan it comes out of the plan instead.
    public var costUSD: Double
    public var latest: [UsageEntry]
    public init(requests: Int, worked: Int, failed: Int, instant: Int, costUSD: Double, latest: [UsageEntry]) {
        self.requests = requests; self.worked = worked; self.failed = failed; self.instant = instant; self.costUSD = costUSD; self.latest = latest
    }
}

/// Completed text only, with stable IDs for reconnects.
public struct HistoryTurn: Codable, Sendable, Equatable {
    public let id: UUID, chat: UUID, createdAt: Date
    public let text: String, answer: String
    public let status: RequestStatus
    public init(id: UUID, chat: UUID, createdAt: Date, text: String, answer: String, status: RequestStatus) {
        self.id = id; self.chat = chat; self.createdAt = createdAt
        self.text = text; self.answer = answer; self.status = status
    }
    public var size: Int { text.utf8.count + answer.utf8.count }
}

/// Phone → Mac.
public enum ClientMessage: Codable, Sendable, Equatable {
    case ask(id: UUID, text: String, backend: Backend, folder: String?, chat: UUID? = nil, spoken: Bool? = nil)
    case cancel(id: UUID)
    case answer(id: UUID, questionId: String, value: String)
    case resume(id: UUID, afterSeq: Int)
    case pairRequest(deviceName: String, code: String)
    case screenStart(displayId: UInt32?, maxWidth: Int)
    /// Sent automatically after a reconnect; the Mac refuses it if its user pressed Stop.
    case screenResume(displayId: UInt32?, maxWidth: Int)
    case screenStop
    case videoAck(seq: UInt32)
    case control(enabled: Bool)
    case input(InputEvent)
    case usage
    case clearUsage
    /// What Tether remembers about the person, and forgetting one thing.
    case memories
    case forget(UUID)
    case setBrain(Brain)
    /// The person is about to ask something in this chat. (A Mac that doesn't know this message ignores it.)
    case getReady(chat: UUID?)
    case chatEdits([ChatChange])
    case historyRequest(known: [UUID])
    case exchange(UUID, Exchange)
    case jobAlerts(token: String?, sandbox: Bool)
    case desk(UUID, DeskRequest)
    case ping
}

/// One thing the person asked Tether to remember.
public struct MemoryFact: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID, text: String, added: Date
    public init(id: UUID, text: String, added: Date) { self.id = id; self.text = text; self.added = added }
}

/// Mac → phone.
public struct ChatExcerpt: Codable, Equatable, Sendable {
    public let question: String
    public let answer: String
    public init(question: String, answer: String) {
        self.question = question
        self.answer = answer
    }
}

public enum ServerMessage: Codable, Sendable, Equatable {
    case step(id: UUID, seq: Int, text: String)
    case partial(id: UUID, seq: Int, text: String)
    case answer(id: UUID, seq: Int, text: String, status: RequestStatus)
    case question(id: UUID, seq: Int, questionId: String, kind: QuestionKind, text: String, detail: String?, options: [String])
    case questionClosed(id: UUID, seq: Int, questionId: String, outcome: String)
    case screenshot(id: UUID, seq: Int, jpeg: Data)
    case status(HelperStatus)
    case pairResult(accepted: Bool, macName: String)
    case videoFormat(width: Int, height: Int, parameterSets: [Data])
    case error(message: String)
    /// Another device connected to this Mac; this one should stop reconnecting.
    case replaced
    case usage(UsageReport)
    case memories([MemoryFact])
    /// Explicit Mac-to-phone transfer. Never an instruction to execute.
    case chatLibrary(enabled: Bool, edits: [ChatChange])
    case historyTurns([HistoryTurn])
    case sharedChat([ChatExcerpt])
    case exchange(UUID, ExchangeResult)
    case jobAlertsReady(Bool)
    case desk(UUID, DeskSnapshot)
    case pong
}

public enum WireCodec {
    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let e = JSONEncoder()
        e.dataEncodingStrategy = .base64
        e.outputFormatting = [.sortedKeys]
        return try e.encode(value)
    }

    public static func decode<T: Decodable>(_: T.Type, from data: Data) throws -> T {
        let d = JSONDecoder()
        d.dataDecodingStrategy = .base64
        return try d.decode(T.self, from: data)
    }
}
