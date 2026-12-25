import Foundation
import RemoteCore

public enum CoordinatorError: Error, Equatable, Sendable {
    case busy, unknownBackend, folderNotAllowed, privateMode
}

/// Runs the phones' requests, numbers each one's messages, keeps them for replay after a reconnect,
/// and sends a screenshot after each answer. The Mac itself does one thing at a time (there's one mouse);
/// coding jobs run side by side, one to a folder.
public actor RequestCoordinator {
    struct RequestState {
        let id: UUID
        let text: String
        let backend: Backend
        let folder: String?
        /// The phone that started it (identity key); nil in local tests.
        let owner: Data?
        let chat: UUID?
        let began = Date()
        var seq = 0
        var buffer: [ServerMessage] = []
        var finished = false
        /// Its answer is in; only the closing screenshot is left, which doesn't hold up the next request.
        var answered = false
        var cancelled = false
        var status: RequestStatus?
        var how: String?
        var costUSD: Double?
        var steps = 0
    }

    public static let maxCodingJobs = 3
    /// Requests made on the Mac itself, rather than by a phone.
    public static let thisMac = Data("this Mac".utf8)
    public static let sessionReuseWindow: TimeInterval = 30 * 60

    private let backends: [Backend: any AgentBackend]
    private let screenshots: (any Screenshotting)?
    private let folders: FolderAllowlist
    private let usage: UsageLog?
    /// A coding agent can propose arbitrary commands. Its confirmations always require a decision.
    private let askFirst: @Sendable () -> Bool
    /// Gets each message and the phone it's for.
    /// Live events only. Replaying old messages must never send push notifications.
    private var alert: (@Sendable (ServerMessage, Data) async -> Void)?
    func setAlertSink(_ sink: @escaping @Sendable (ServerMessage, Data) async -> Void) { alert = sink }
    private var sink: (@Sendable (ServerMessage, Data?) async -> Void)?
    /// Everything, for the Mac's own window: each request as it starts, then its messages.
    private var observer: (@Sendable (CoordinatorEvent) async -> Void)?
    /// Also forget what that phone set up (its routines and memories).
    private var onRevoke: (@Sendable (Data) async -> Void)?
    public func setOnRevoke(_ f: @escaping @Sendable (Data) async -> Void) { onRevoke = f }
    private var onIdleChange: (@Sendable () async -> Void)?
    private var running: [RequestState] = []
    /// Finished lately, so a phone that was away can still get the answer.
    private var recent: [RequestState] = []
    /// Last session per phone + agent + folder + chat, so a follow-up continues the same conversation.
    private var sessions: [String: (token: String, at: Date)] = [:]
    /// Phones revoked while running; nothing is replayed to them.
    private var revokedOwners: Set<Data> = []

    public init(backends: [Backend: any AgentBackend], screenshots: (any Screenshotting)?, folders: FolderAllowlist, usage: UsageLog? = nil,
                askFirst: @escaping @Sendable () -> Bool = { true }) {
        self.backends = backends; self.screenshots = screenshots; self.folders = folders; self.usage = usage; self.askFirst = askFirst
    }

    public func setSink(_ s: @escaping @Sendable (ServerMessage) async -> Void) { sink = { m, _ in await s(m) } }
    public func setOwnedSink(_ s: @escaping @Sendable (ServerMessage, Data?) async -> Void) { sink = s }
    public func setObserver(_ f: @escaping @Sendable (CoordinatorEvent) async -> Void) { observer = f }
    public func setOnIdleChange(_ f: @escaping @Sendable () async -> Void) { onIdleChange = f }

    private var handoff: (@MainActor @Sendable (Data, UUID) -> String?)?
    public func setHandoff(_ provider: @escaping @MainActor @Sendable (Data, UUID) -> String?) {
        handoff = provider
    }
    private var privateMode = false
    public func setPrivate(_ enabled: Bool) async {
        privateMode = enabled
        if enabled {
            for i in running.indices { running[i].cancelled = true }
            await cancelAll()
        }
    }

    public var busyRequestId: UUID? { running.first?.id }
    public var runningIds: [UUID] { running.map(\.id) }

    public func start(id: UUID, text: String, backend kind: Backend, folder: String?, owner: Data? = nil, chat: UUID? = nil, unattended: Bool = false, spoken: Bool = false) async throws {
        guard !privateMode else { throw CoordinatorError.privateMode }
        guard let backend = backends[kind] else { throw CoordinatorError.unknownBackend }
        guard !running.contains(where: { $0.id == id }) else { return }
        if let owner { revokedOwners.remove(owner) }   // paired again
        var folderURL: URL?
        if kind == .mac {
            guard !running.contains(where: { $0.backend == .mac && !$0.answered }) else { throw CoordinatorError.busy }
        } else {
            guard let folder, let stored = folders.match(folder) else { throw CoordinatorError.folderNotAllowed }
            folderURL = URL(fileURLWithPath: stored)
            let coding = running.filter { $0.backend != .mac && !$0.answered }
            guard coding.count < Self.maxCodingJobs, !coding.contains(where: { $0.folder == stored }) else { throw CoordinatorError.busy }
        }
        let key = Self.key(owner, kind, folderURL?.path, chat)
        let resume = sessions[key].flatMap { chat != nil || Date().timeIntervalSince($0.at) < Self.sessionReuseWindow ? $0.token : nil }
        running.append(RequestState(id: id, text: text, backend: kind, folder: folderURL?.path, owner: owner, chat: chat))
        var previous: String?
        if kind == .mac, let chat, let owner, !unattended {
            previous = await handoff?(owner, chat)
        }
        await observer?(.started(id: id, text: text, backend: kind, folder: folderURL?.path, chat: chat, owner: owner))
        await onIdleChange?()
        if let f = folderURL, folders.match(f.path) != f.path {   // re-check right before starting
            running.removeAll { $0.id == id }; await onIdleChange?(); throw CoordinatorError.folderNotAllowed
        }
        guard let c = running.first(where: { $0.id == id }), !c.cancelled else {           // revoked or stopped while starting
            await finish(id, "Cancelled", .cancelled); return
        }
        let stream = backend.run({ var r = AgentRequest(id: id, text: text, folder: folderURL, resumeToken: previous == nil ? resume : nil, owner: owner); r.handoffContext = previous; r.unattended = unattended; r.spoken = spoken; return r }())
        Task { await self.pump(stream, id: id, sessionKey: key, backend: backend) }
    }

    /// The person opened the app, started talking or typing: get going before they finish.
    public func prepare(owner: Data?, chat: UUID?) async {
        guard !privateMode, let mac = backends[.mac], !running.contains(where: { $0.backend == .mac && !$0.answered }) else { return }
        await mac.prepare(resumeToken: sessions[Self.key(owner, .mac, nil, chat)]?.token)
    }

    private static func key(_ owner: Data?, _ kind: Backend, _ folder: String?, _ chat: UUID?) -> String {
        "\(owner?.base64EncodedString() ?? "-")|\(kind.rawValue)|\(folder ?? "")|\(chat?.uuidString ?? "")"
    }

    private func pump(_ stream: AsyncThrowingStream<AgentEvent, Error>, id: UUID, sessionKey: String, backend: any AgentBackend) async {
        var allowed: Set<String> = []          // questions answered without asking
        var repeats: [String: Int] = [:]
        do {
            for try await event in stream {
                switch event {
                case .step(let t): await emit(id) { .step(id: id, seq: $0, text: t) }
                case .partial(let t): await emit(id) { .partial(id: id, seq: $0, text: t) }
                case .question(let q, .confirm, let text, let detail, _) where backend.kind == .mac && !askFirst() && repeats[text + (detail ?? ""), default: 0] < 3:
                    // The same question over and over (a failing "Try again?") does reach the phone.
                    repeats[text + (detail ?? ""), default: 0] += 1
                    allowed.insert(q)
                    await emit(id) { .step(id: id, seq: $0, text: "Allowed automatically: " + (detail ?? text)) }
                    if !privateMode, running.contains(where: { $0.id == id && !$0.cancelled }) { await backend.answer(id: id, questionId: q, value: "y") }
                case .questionClosed(let q, _) where allowed.contains(q): break
                case .question(let q, let kind, let text, let detail, let options):
                    await emit(id) { .question(id: id, seq: $0, questionId: q, kind: kind, text: text, detail: detail, options: options) }
                case .questionClosed(let q, let outcome):
                    await emit(id) { .questionClosed(id: id, seq: $0, questionId: q, outcome: outcome) }
                case .sessionToken(let t):
                    if let c = running.first(where: { $0.id == id }), !c.cancelled { sessions[sessionKey] = (t, Date()) }
                case .usage(let how, let cost): update(id) { $0.how = how; $0.costUSD = cost ?? $0.costUSD }
                case .finished(let text, let status):
                    await finish(id, text, status)
                    return
                }
            }
            await finish(id, "The agent stopped without an answer.", .failed)
        } catch {
            await finish(id, "Something went wrong: \(error.localizedDescription)", .failed)
        }
    }

    private func update(_ id: UUID, _ change: (inout RequestState) -> Void) {
        if let i = running.firstIndex(where: { $0.id == id }) { change(&running[i]) }
    }

    private func emit(_ id: UUID, _ make: (Int) -> ServerMessage) async {
        guard let i = running.firstIndex(where: { $0.id == id }), !running[i].finished else { return }
        running[i].seq += 1
        let owner = running[i].owner
        let m = make(running[i].seq)
        // A half-written answer is only worth keeping until the next bit of it.
        if case .partial = m, case .partial = running[i].buffer.last { running[i].buffer.removeLast() }
        running[i].buffer.append(m)
        if case .step = m { running[i].steps += 1 }
        if let owner, owner != Self.thisMac, !privateMode, !revokedOwners.contains(owner) {
            switch m {
            case .answer, .question: await alert?(m, owner)
            default: break
            }
        }
        await sink?(m, owner)
        await observer?(.message(m))
    }

    private func finish(_ id: UUID, _ text: String, _ status: RequestStatus) async {
        guard let s = running.first(where: { $0.id == id }), !s.finished, !s.answered else { return }
        // Free the Mac slot before publishing completion. Observers can start the next voice task immediately.
        update(id) { $0.answered = true }
        await emit(id) { .answer(id: id, seq: $0, text: text, status: status) }
        usage?.add(UsageEntry(at: s.began, text: ScreenArea.visibleText(s.text), backend: s.backend, how: s.how ?? s.backend.rawValue, status: status,
                              seconds: Date().timeIntervalSince(s.began), costUSD: s.costUSD, steps: s.steps), owner: s.owner)
        if !privateMode, !s.cancelled, ScreenArea(request: s.text) == nil, let shots = screenshots, let jpeg = try? await shots.captureMainDisplayJPEG(width: 1200, quality: 0.7) {
            await emit(id) { .screenshot(id: id, seq: $0, jpeg: jpeg) }
        }
        if let i = running.firstIndex(where: { $0.id == id }) {
            var done = running.remove(at: i)
            done.finished = true
            if !(done.owner.map(revokedOwners.contains) ?? false) { recent.append(done) }
            if recent.count > 10 { recent.removeFirst() }
        }
        await onIdleChange?()
        // The likeliest next request is a follow-up to this one.
        if s.backend == .mac, s.how != UsageEntry.instant {
            Task { try? await Task.sleep(for: .milliseconds(700)); await self.prepare(owner: s.owner, chat: s.chat) }
        }
    }

    private func owned(_ id: UUID, by phone: Data?) -> (any AgentBackend)? {
        // The person at the Mac may answer or stop anything.
        running.first { $0.id == id && ($0.owner == phone || phone == Self.thisMac) }.flatMap { backends[$0.backend] }
    }

    public func answer(id: UUID, questionId: String, value: String, from phone: Data? = nil) async {
        await owned(id, by: phone)?.answer(id: id, questionId: questionId, value: value)
    }

    public func cancel(id: UUID, from phone: Data? = nil) async {
        guard let backend = owned(id, by: phone) else { return }
        update(id) { $0.cancelled = true }
        await backend.cancel(id: id)
    }

    public func replay(id: UUID, afterSeq: Int, for phone: Data? = nil) async {
        guard afterSeq >= 0, afterSeq < Int.max else { return }   // phone-supplied: never trust the range
        if let phone, revokedOwners.contains(phone) { return }
        let known = running + recent
        if !known.contains(where: { $0.id == id }) {   // e.g. the helper restarted: tell the phone so its card stops spinning
            await sink?(.answer(id: id, seq: afterSeq + 1, text: "Your Mac restarted, so this request was lost.", status: .failed), phone)
            return
        }
        let state = known.first { $0.id == id && $0.owner == phone }
        for m in state?.buffer ?? [] where (m.sequence ?? 0) > afterSeq { await sink?(m, phone) }
    }

    /// A phone was unpaired: stop its requests and forget what it was sent.
    public func revoke(owner: Data) async {
        revokedOwners.insert(owner)
        let prefix = owner.base64EncodedString() + "|"
        sessions = sessions.filter { !$0.key.hasPrefix(prefix) }
        recent.removeAll { $0.owner == owner }
        usage?.forget(owner: owner)
        await onRevoke?(owner)                     // now, and again once its requests have stopped
        for i in running.indices where running[i].owner == owner { running[i].cancelled = true }
        for _ in 0..<50 where running.contains(where: { $0.owner == owner }) {
            for s in running where s.owner == owner { await backends[s.backend]?.cancel(id: s.id) }
            try? await Task.sleep(for: .milliseconds(20))
        }
        if running.contains(where: { $0.owner == owner }) {   // an agent never finished: drop it anyway
            running.removeAll { $0.owner == owner }
            await onIdleChange?()
        }
        recent.removeAll { $0.owner == owner }
        await onRevoke?(owner)
    }

    /// Esc twice at the Mac: stops whatever is using the Mac itself. Coding jobs carry on. Returns what was stopped.
    @discardableResult
    public func stopMac() async -> [UUID] {
        let ids = running.filter { $0.backend == .mac && !$0.answered }.map(\.id)
        for i in running.indices where ids.contains(running[i].id) { running[i].cancelled = true }      // even one still starting
        for id in ids { await backends[.mac]?.cancel(id: id) }
        return ids
    }

    /// Stops whatever is running (helper quitting).
    public func cancelAll() async {
        for s in running { await backends[s.backend]?.cancel(id: s.id) }
    }
}

/// Two presses within a second, like Esc twice.
public struct DoublePress: Sendable {
    public var window = 1.0
    private var last: Double?
    public init() {}
    /// True on the second press inside the window.
    public mutating func press(at t: Double) -> Bool {
        if let l = last, t - l >= 0, t - l <= window { last = nil; return true }
        last = t
        return false
    }
}

public enum CoordinatorEvent: Sendable {
    case started(id: UUID, text: String, backend: Backend, folder: String?, chat: UUID?, owner: Data?)
    case message(ServerMessage)
}

extension ServerMessage {
    /// The per-request sequence number, for messages that belong to a request.
    public var sequence: Int? {
        switch self {
        case .step(_, let s, _), .partial(_, let s, _), .answer(_, let s, _, _), .question(_, let s, _, _, _, _, _),
             .questionClosed(_, let s, _, _), .screenshot(_, let s, _): return s
        default: return nil
        }
    }
}
