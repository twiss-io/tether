import Foundation
import Observation
import RemoteCore

public struct PendingQuestion: Equatable, Sendable, Codable {
    public var id: String
    public var kind: QuestionKind
    public var text: String
    public var detail: String?
    public var options: [String]
    public init(id: String, kind: QuestionKind, text: String, detail: String?, options: [String]) {
        self.id = id; self.kind = kind; self.text = text; self.detail = detail; self.options = options
    }
}

public struct RequestCard: Identifiable, Equatable, Sendable, Codable {
    public var id: UUID
    public var text: String
    public var backend: Backend
    public var folder: String?
    public var steps: [String] = []
    public var partial: String = ""
    public var answer: String?
    public var status: RequestStatus?
    public var question: PendingQuestion?
    public var closedNote: String?
    public var screenshot: Data?
    public var lastSeq: Int = 0
    public var createdAt = Date()
    /// The chat it belongs to (nil in history saved before chats existed).
    public var chat: UUID?
    /// Where it was asked: a phone's name, or nil for here.
    public var from: String?
    public var phoneOwner: Data?
    var savedEdits: [ChatChange]?

    public var isRunning: Bool { status == nil }
}

public struct Chat: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var preview: String
    public var date: Date
    public var backend: Backend
    public var folder: String?
    public var isRunning: Bool
    public var isPinned = false
    public var isArchived = false
}

/// The phone's list of requests and everything the Mac sent back for each.
@MainActor @Observable
public final class ConversationStore {
    public private(set) var cards: [RequestCard] = []

    public init() {}

    public func addPending(id: UUID, text: String, backend: Backend, folder: String? = nil, chat: UUID? = nil, from: String? = nil, phoneOwner: Data? = nil) {
        guard !cards.contains(where: { $0.id == id }) else { return }
        cards.append(RequestCard(id: id, text: ScreenArea.visibleText(text), backend: backend, folder: folder, chat: chat ?? currentChat, from: from, phoneOwner: phoneOwner))
    }

    /// A request that never reached the Mac (e.g. refused) ends with this message.
    public func fail(id: UUID, message: String) {
        guard let i = cards.firstIndex(where: { $0.id == id }), cards[i].status == nil else { return }
        cards[i].answer = message
        cards[i].status = .failed
    }

    /// The request in progress in the open chat.
    public var activeRequestId: UUID? { messages.last(where: { $0.isRunning })?.id }
    /// Every request in progress, in any chat.
    public var running: [UUID] { cards.filter(\.isRunning).map(\.id) }

    public func lastSeq(for id: UUID) -> Int { cards.first { $0.id == id }?.lastSeq ?? 0 }

    var edits: [UUID: [ChatChange.Field: ChatChange]] = [:]
    @ObservationIgnored public var onEdit: ((ChatChange) -> Void)?
    var dismissed = Set<UUID>()
    public func clear() {
        dismissed.formUnion(cards.filter { !$0.isRunning }.map(\.id))
        cards.removeAll { !$0.isRunning }
        edits = edits.filter { id, _ in cards.contains { Self.chat(of: $0) == id } }
    }

    /// Forget everything, running requests included (unpairing).
    public func clearAll() { cards.removeAll(); edits.removeAll(); dismissed.removeAll(); newChat() }

    // MARK: Chats

    /// The open chat. New requests go here.
    public var currentChat = UUID()

    static let legacyChat = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
    static func chat(of card: RequestCard) -> UUID { card.chat ?? legacyChat }

    public var messages: [RequestCard] { cards.filter { Self.chat(of: $0) == currentChat } }

    /// Every chat with something in it, most recently used first.
    public var chats: [Chat] { library.filter { !trashed($0.id) } }
    public var trash: [Chat] { library.filter { trashed($0.id) } }
    private var library: [Chat] {
        Dictionary(grouping: cards, by: Self.chat(of:)).compactMap { id, cards in
            guard let first = cards.first, let last = cards.last else { return nil }
            let title = edits[id]?[.title]?.value ?? ""
            return Chat(id: id, title: title.isEmpty ? first.text : title, preview: last.answer ?? last.text, date: last.createdAt,
                        backend: last.backend, folder: last.folder, isRunning: cards.contains(where: \.isRunning),
                        isPinned: edits[id]?[.pin]?.value == "1", isArchived: edits[id]?[.archive]?.value == "1")
        }.sorted { $0.isPinned == $1.isPinned ? $0.date > $1.date : $0.isPinned }
    }

    public func newChat() { currentChat = UUID() }

    public func delete(chat: UUID) {
        edits.removeValue(forKey: chat)
        dismissed.formUnion(cards.filter { Self.chat(of: $0) == chat }.map(\.id))
        cards.removeAll { Self.chat(of: $0) == chat }
        if currentChat == chat { newChat() }
    }

    /// Chats with any request or answer mentioning the query. Empty query: all of them.
    public func searchChats(_ query: String) -> [Chat] {
        let hits = Set(search(query).map(Self.chat(of:)))
        return chats.filter { hits.contains($0.id) || $0.title.localizedCaseInsensitiveContains(query) }
    }

    // Only completed text. Never infer a legacy phone's identity from its display name.
    public func history(for phone: Data, excluding known: Set<UUID>) -> [HistoryTurn] {
        cards.suffix(400).compactMap { card in
            guard card.backend == .mac, !known.contains(card.id),
                  card.phoneOwner == phone || (card.phoneOwner == nil && card.from == nil),
                  let status = card.status, let answer = card.answer else { return nil }
            let turn = HistoryTurn(id: card.id, chat: Self.chat(of: card), createdAt: card.createdAt,
                                   text: card.text, answer: answer, status: status)
            return turn.size <= 64000 ? turn : nil
        }
    }

    public func mergeHistory(_ turns: [HistoryTurn], from name: String) {
        var known = Set(cards.map(\.id)).union(dismissed)
        var updated = cards
        for t in turns where t.size <= 64000 && known.insert(t.id).inserted {
            updated.append(RequestCard(id: t.id, text: t.text, backend: .mac, answer: t.answer,
                                       status: t.status, createdAt: t.createdAt, chat: t.chat, from: name))
        }
        guard updated.count != cards.count else { return }
        cards = updated.sorted { $0.createdAt < $1.createdAt }
    }

    // MARK: History

    public var historyLimit = 100
    public static let defaultHistoryLimit = 100
    public static let screenshotLimit = 20

    /// Saves the latest requests (screenshots only for the newest few, to keep the file small).
    public func save(to url: URL) throws {
        var kept = Array(cards.suffix(historyLimit))
        // Save metadata once per chat, in the same atomic write and legacy array format.
        var saved = Set<UUID>()
        for index in kept.indices.reversed() {
            let id = Self.chat(of: kept[index])
            if saved.insert(id).inserted, let fields = edits[id] { kept[index].savedEdits = Array(fields.values) }
        }
        let firstWithShot = max(0, kept.count - Self.screenshotLimit)
        for i in kept.indices where i < firstWithShot { kept[i].screenshot = nil }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUnlessOpen]   // encrypted while locked
        #else
        let options: Data.WritingOptions = [.atomic]
        #endif
        try JSONEncoder().encode(kept).write(to: url, options: options)
        // Never in iCloud or computer backups (set after every write: an atomic replace drops it).
        var u = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? u.setResourceValues(values)
    }

    /// Loads saved requests. A request that was still running is kept as running, so the session can resume it.
    public func load(from url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        cards = try JSONDecoder().decode([RequestCard].self, from: Data(contentsOf: url))
        let updates = cards.flatMap { $0.savedEdits ?? [] }
        for i in cards.indices { cards[i].savedEdits = nil }
        edits.removeAll()
        currentChat = cards.last.map(Self.chat(of:)) ?? UUID()
        mergeChanges(updates)
    }

    /// Requests whose words or answers contain the query (any case). Empty query: everything, newest first.
    public func search(_ query: String) -> [RequestCard] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let all = cards.reversed().map { $0 }
        guard !q.isEmpty else { return all }
        return all.filter { $0.text.localizedCaseInsensitiveContains(q) || ($0.answer ?? "").localizedCaseInsensitiveContains(q) }
    }

    public func apply(_ m: ServerMessage) {
        guard let seq = m.sequence, let id = m.requestId, let i = cards.firstIndex(where: { $0.id == id }),
              seq > cards[i].lastSeq else { return }
        cards[i].lastSeq = seq
        switch m {
        case .step(_, _, let t): cards[i].steps.append(t)
        case .partial(_, _, let t): cards[i].partial = t
        case .answer(_, _, let t, let s): cards[i].answer = t; cards[i].status = s; cards[i].question = nil
        case .question(_, _, let q, let kind, let text, let detail, let options):
            cards[i].question = PendingQuestion(id: q, kind: kind, text: text, detail: detail, options: options)
            cards[i].closedNote = nil
        case .questionClosed(_, _, let q, let outcome):
            if cards[i].question?.id == q { cards[i].question = nil }
            cards[i].closedNote = outcome
        case .screenshot(_, _, let jpeg): cards[i].screenshot = jpeg
        default: break
        }
    }
}

extension ServerMessage {
    public var sequence: Int? {
        switch self {
        case .step(_, let s, _), .partial(_, let s, _), .answer(_, let s, _, _), .question(_, let s, _, _, _, _, _),
             .questionClosed(_, let s, _, _), .screenshot(_, let s, _): return s
        default: return nil
        }
    }

    public var requestId: UUID? {
        switch self {
        case .step(let id, _, _), .partial(let id, _, _), .answer(let id, _, _, _), .question(let id, _, _, _, _, _, _),
             .questionClosed(let id, _, _, _), .screenshot(let id, _, _): return id
        default: return nil
        }
    }
}
