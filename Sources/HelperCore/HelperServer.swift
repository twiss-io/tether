import Foundation
import RemoteCore
import RemoteTransport

/// Accepts phones on the local network. Only paired phones may do anything other than pair;
/// one phone is active at a time (a new connection replaces the old one).
/// What the menu bar shows.
public struct HelperSnapshot: Equatable, Sendable {
    public var phoneName: String?
    public var viewing: Bool
    public var controlling: Bool
    public var busy: Bool
    public init(phoneName: String?, viewing: Bool, controlling: Bool, busy: Bool) {
        self.phoneName = phoneName; self.viewing = viewing; self.controlling = controlling; self.busy = busy
    }
}

public actor HelperServer {
    public typealias DeskHandler = @MainActor @Sendable (Data, DeskRequest) -> DeskSnapshot?
    private var desk: DeskHandler?
    public func setDesk(_ handler: @escaping DeskHandler) { desk = handler }
    private var exchange = FileExchange()
    private let identity: IdentityKey
    private let macName: String
    private let coordinator: RequestCoordinator
    private let devices: PairedDeviceStore
    private let pairing: PairingController
    private let screen: (any ScreenService)?
    private let injector: (any InputInjecting)?
    private let statusProvider: @Sendable () async -> HelperStatus
    private let handshakeTimeout: Double
    private let idleTimeout: Double
    private let usage: UsageLog?
    private let memory: MemoryStore?
    private let setBrain: (@Sendable (Brain) -> Void)?
    private var listener: WebSocketServer?
    private var active: (session: SecureSession, key: Data, id: UUID)?
    private var historyProvider: (@MainActor @Sendable (Data, Set<UUID>) -> [HistoryTurn])?
    private var library: (@MainActor @Sendable (Data, [ChatChange]) -> [ChatChange]?)?
    public func setLibrary(_ handler: @escaping @MainActor @Sendable (Data, [ChatChange]) -> [ChatChange]?) {
        library = handler
    }

    private func sendLibrary(_ updates: [ChatChange] = []) async {
        guard let target = active, target.id == historyConnection, !privateMode, let library,
              devices.contains(publicKey: target.key), !revoked.contains(target.key) else { return }
        let state = await library(target.key, updates)
        guard target.id == active?.id, !privateMode, !revoked.contains(target.key) else { return }
        try? await target.session.send(ServerMessage.chatLibrary(enabled: state != nil, edits: state ?? []))
    }
    private var historyConnection: UUID?
    private var knownTurns = Set<UUID>()
    private var historyGeneration = 0

    public func setHistoryProvider(_ provider: @escaping @MainActor @Sendable (Data, Set<UUID>) -> [HistoryTurn]) {
        historyProvider = provider
    }

    public func refreshHistory() async {
        guard let target = active, target.id == historyConnection, !privateMode, let historyProvider else { return }
        historyGeneration &+= 1
        let generation = historyGeneration
        // Recheck the Mac's permission before each bounded batch. A concurrent refresh
        // takes over from the last delivered ID. Clients tolerate overlapping batches.
        while generation == historyGeneration {
            let turns = await historyProvider(target.key, knownTurns)
            guard generation == historyGeneration, active?.id == target.id, !privateMode,
                  !revoked.contains(target.key), devices.contains(publicKey: target.key) else { return }
            var batch: [HistoryTurn] = []
            var bytes = 0
            for turn in turns where !knownTurns.contains(turn.id) && turn.size <= 64000 {
                guard bytes + turn.size <= 96000, batch.count < 400 else { break }
                bytes += turn.size
                batch.append(turn)
            }
            guard !batch.isEmpty else { break }
            do { try await target.session.send(ServerMessage.historyTurns(batch)) }
            catch { target.session.close(); return }
            guard active?.id == target.id else { return }
            knownTurns.formUnion(batch.map(\.id))
            if batch.count == turns.count { break }
        }
        if generation == historyGeneration { await sendLibrary() }
    }

    private var controlling = false
    /// Bumped by every stop; a screen start that finishes under an old value is undone.
    private var screenGeneration = 0
    /// Phones revoked while this helper runs, refused even if removing them from disk failed.
    private var revoked: Set<Data> = []
    /// Phones whose screen sharing the Mac user stopped; automatic resumes are refused until the phone asks again.
    private var stoppedByMac: Set<Data> = []
    private var onChange: (@Sendable () async -> Void)?
    public private(set) var activePhoneName: String?

    /// A phone sees and forgets only what it asked to remember; the Mac's window shows everything.
    private func memoryList(owner: Data) -> [MemoryFact] {
        memory?.facts.filter { $0.owner == owner }.map { MemoryFact(id: $0.id, text: $0.text, added: $0.added) } ?? []
    }

    public init(identity: IdentityKey, macName: String, coordinator: RequestCoordinator, devices: PairedDeviceStore,
                pairing: PairingController, screen: (any ScreenService)?, injector: (any InputInjecting)?,
                statusProvider: @escaping @Sendable () async -> HelperStatus, handshakeTimeout: Double = 10, idleTimeout: Double = 20, usage: UsageLog? = nil, setBrain: (@Sendable (Brain) -> Void)? = nil, memory: MemoryStore? = nil) {
        self.usage = usage; self.setBrain = setBrain; self.memory = memory
        self.handshakeTimeout = handshakeTimeout; self.idleTimeout = idleTimeout
        self.identity = identity; self.macName = macName; self.coordinator = coordinator; self.devices = devices
        self.pairing = pairing; self.screen = screen; self.injector = injector; self.statusProvider = statusProvider
    }

    /// Starts listening (and advertising over Bonjour when `advertise`). Returns the port.
    public func start(port: UInt16?, advertise: Bool = true) async throws -> UInt16 {
        // A fixed port can stay busy for a moment after the previous helper quits: retry for a few seconds.
        var attempt = 0
        var l: WebSocketServer
        var bound: UInt16
        while true {
            l = try WebSocketServer(port: port, bonjourName: advertise ? macName : nil)
            do { bound = try await l.port; break } catch {
                l.stop()
                attempt += 1
                guard port != nil, attempt < 20 else { throw error }
                try await Task.sleep(for: .milliseconds(250))
            }
        }
        listener = l
        await coordinator.setAlertSink { [weak self] m, owner in await self?.pushAlert(m, owner: owner) }
        await coordinator.setOwnedSink { [weak self] m, owner in await self?.send(m, to: owner) }
        await coordinator.setOnIdleChange { [weak self] in await self?.pushStatus() }
        Task { [weak self] in
            for await conn in l.newConnections { Task { await self?.handle(conn) } }
        }
        return bound
    }

    /// Also takes phones that arrive another way (the relay). They pass the same handshake
    /// and revocation checks, but must already be paired: pairing only happens on the local network.
    public func serve(_ conns: AsyncStream<WebSocketConnection>) {
        Task { [weak self] in
            for await conn in conns { Task { await self?.handle(conn, relayed: true) } }
        }
    }

    public func stop() async {
        listener?.stop(); listener = nil
        await coordinator.cancelAll()
        await disconnectAll()
    }

    private var alerts = [Data: JobAlertDestination]()
    private let provider = JobPushProvider.configured()

    private func pushAlert(_ message: ServerMessage, owner: Data) {
        guard !privateMode, !revoked.contains(owner), devices.contains(publicKey: owner),
              let destination = alerts[owner], let provider, let event = JobPushEvent(message) else { return }
        Task {
            guard !privateMode, alerts[owner] == destination else { return }
            if !(await provider.deliver(event, to: destination)), alerts[owner] == destination {
                alerts[owner] = nil
                await send(.jobAlertsReady(false), to: owner)
            }
        }
    }

    private var privateMode = false
    public func setPrivate(_ enabled: Bool) async {
        privateMode = enabled
        if enabled { await disconnectAll() }
        await coordinator.setPrivate(enabled)
        await onChange?()
    }

    public func disconnectAll() async {
        exchange = FileExchange()
        active?.session.close(); active = nil; activePhoneName = nil
        await stopScreen()
    }

    /// Cuts off a phone (e.g. after Revoke): closes its connection and stops anything it started.
    public func disconnect(publicKey: Data) async {
        alerts[publicKey] = nil
        revoked.insert(publicKey)
        if active?.key == publicKey { await disconnectAll() }
        await coordinator.revoke(owner: publicKey)
    }

    public struct HandoffTarget: Sendable {
        public let name: String
        public let fingerprint: String
        fileprivate let connection: UUID
    }

    public var handoffTarget: HandoffTarget? {
        guard !privateMode, let active, let name = activePhoneName, !revoked.contains(active.key) else { return nil }
        return HandoffTarget(name: name, fingerprint: PairingCheck.fingerprint(active.key), connection: active.id)
    }

    /// A reconnection, even by the same phone, invalidates the confirmation.
    public func share(_ turns: [ChatExcerpt], with target: HandoffTarget) async -> Bool {
        guard !privateMode, let active, active.id == target.connection, !revoked.contains(active.key),
              devices.contains(publicKey: active.key), (1...20).contains(turns.count),
              turns.allSatisfy({ $0.question.utf8.count + $0.answer.utf8.count <= 16000 }) else { return false }
        do {
            try await active.session.send(ServerMessage.sharedChat(turns))
            return true
        } catch { return false }
    }

    public var isControlling: Bool { controlling }

    public func snapshot() async -> HelperSnapshot {
        let viewing = await screen?.isViewing ?? false
        let busy = await coordinator.busyRequestId != nil
        return HelperSnapshot(phoneName: activePhoneName, viewing: viewing, controlling: controlling, busy: busy)   // local state read last
    }

    /// The pairing controller (tests open new codes through it).
    public var pairingForTests: PairingController { pairing }

    /// A phone that pairs again after being revoked is welcome back.
    public func allowAgain(publicKey: Data) { revoked.remove(publicKey) }

    /// The Mac user's Stop (menu or badge): stops viewing and control and remembers it for this phone.
    public func stopScreen(byMacUser: Bool) async {
        if byMacUser, let key = active?.key { stoppedByMac.insert(key) }
        await stopScreen()
    }

    /// Stops live viewing and control.
    public func stopScreen() async {
        screenGeneration += 1
        controlling = false
        await injector?.releaseAll()
        await screen?.stop()
        await pushStatus()
    }

    /// Called whenever viewing, control or the active phone changes (the menu bar app updates its indicator).
    public func setOnChange(_ f: @escaping @Sendable () async -> Void) { onChange = f }

    public func pushStatus() async {
        await onChange?()
        var st = await statusProvider()
        st.viewing = await screen?.isViewing ?? false
        st.controlling = controlling
        st.screenStoppedByMac = active.map { stoppedByMac.contains($0.key) } ?? false
        st.busyRequestId = await coordinator.busyRequestId
        st.runningIds = await coordinator.runningIds
        await send(.status(st))
    }

    /// `owner`: only if that phone is the one connected (nil: whichever is).
    private func send(_ m: ServerMessage, to owner: Data? = nil) async {
        guard let s = active?.session, owner == nil || active?.key == owner else { return }
        try? await s.send(m)
    }

    // MARK: Connections

    private func handle(_ conn: WebSocketConnection, relayed: Bool = false) async {
        guard !privateMode else { conn.close(); return }
        trace(relayed ? "connection through the relay" : "connection from \(conn.remoteHost ?? "?")")
        if !relayed {
            guard let host = conn.remoteHost, AddressFilter.isAllowed(host) else { trace("refused address"); conn.close(); return }
        }
        // Socket reads don't respond to task cancellation, so a deadline closes the connection instead.
        let deadline = Task { try await Task.sleep(for: .seconds(handshakeTimeout * (devices.all().isEmpty ? 3 : 1))); conn.close() }
        guard let session = try? await SecureSession.accept(conn, identity: identity) else { trace("handshake failed"); deadline.cancel(); return }
        trace("handshake ok")
        let key = session.peerIdentity
        if privateMode || revoked.contains(key) { deadline.cancel(); session.close(); return }
        if !devices.contains(publicKey: key) {
            // New phones pair on the local network only, whatever the phone's app does.
            guard !relayed, await pair(session, deadline: deadline) else { deadline.cancel(); session.close(); return }
        }
        deadline.cancel()
        let id = UUID()
        if let old = active {
            // A fresh connection starts clean: viewing and control are never carried over.
            if old.key != key { try? await old.session.send(ServerMessage.replaced) }
            old.session.close()
            active = nil
            await stopScreen()
        }
        // Revoked while the steps above were waiting? Then never let it in.
        guard !privateMode, devices.contains(publicKey: key), !revoked.contains(key) else { session.close(); return }
        exchange = FileExchange()
        active = (session, key, id)
        activePhoneName = devices.name(for: key)
        await pushStatus()
        // A phone that goes silent (Wi-Fi dropped without closing) is cut off; it pings every few seconds.
        let heard = ActivityClock()
        let limit = idleTimeout
        let watchdog = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(min(limit / 3, 2)))
                if heard.idle > limit { session.close(); return }
            }
        }
        defer { watchdog.cancel() }
        // Always be reading, even while a message is being handled: a reply to a phone that just vanished can hang
        // until the connection is closed, and only reading notices that the phone is gone.
        let (frames, incoming) = AsyncStream<Frame>.makeStream()
        let reader = Task {
            while let frame = try? await session.receive() { heard.touch(); incoming.yield(frame) }
            session.close()      // releases any hung reply
            incoming.finish()
        }
        defer { reader.cancel(); session.close() }
        for await frame in frames {
            guard !privateMode, devices.contains(publicKey: key), !revoked.contains(key), active?.id == id else { session.close(); break }   // revoked or replaced
            if case .json(let d) = frame, let m = try? WireCodec.decode(ClientMessage.self, from: d) { await route(m, session: session, phone: key) }
        }
        if active?.id == id {
            exchange = FileExchange()
            active = nil; activePhoneName = nil
            controlling = false
            screenGeneration += 1
            await screen?.stop()
            await onChange?()
        }
    }

    /// An unknown phone's first message must be a valid pairing request (before the connection deadline).
    private func trace(_ s: String) {
        if ProcessInfo.processInfo.environment["TETHER_TRACE"] != nil { FileHandle.standardError.write(Data(("[server] " + s + "\n").utf8)) }
    }

    private func pair(_ session: SecureSession, deadline: Task<Void, Error>) async -> Bool {
        guard let frame = try? await session.receive(),
              case .json(let d) = frame, let m = try? WireCodec.decode(ClientMessage.self, from: d),
              case .pairRequest(let name, let code) = m else { return false }
        deadline.cancel()   // a real request: give the Mac user time to compare the code and decide
        let ok = await pairing.handle(deviceName: name, code: code, publicKey: session.peerIdentity)
        if ok { revoked.remove(session.peerIdentity) }
        try? await session.send(ServerMessage.pairResult(accepted: ok, macName: macName))
        return ok
    }

    private func route(_ m: ClientMessage, session: SecureSession, phone: Data) async {
        switch m {
        case .ask(let id, let text, let backend, let folder, let chat, let spoken):
            do { try await coordinator.start(id: id, text: text, backend: backend, folder: folder, owner: phone, chat: chat, spoken: spoken == true) }
            catch let e as CoordinatorError { try? await session.send(ServerMessage.answer(id: id, seq: 1, text: Self.describe(e, backend), status: .failed)) }
            catch { try? await session.send(ServerMessage.answer(id: id, seq: 1, text: "Couldn't start: \(error.localizedDescription)", status: .failed)) }
        case .cancel(let id): await coordinator.cancel(id: id, from: phone)
        case .answer(let id, let q, let v): await coordinator.answer(id: id, questionId: q, value: v, from: phone)
        case .resume(let id, let after): await coordinator.replay(id: id, afterSeq: after, for: phone)
        case .usage: if let usage { try? await session.send(ServerMessage.usage(usage.report(owner: phone))) }
        case .setBrain(let b): setBrain?(b); await pushStatus()
        case .clearUsage:
            usage?.forget(owner: phone)
            if let usage { try? await session.send(ServerMessage.usage(usage.report(owner: phone))) }
        case .memories: try? await session.send(ServerMessage.memories(memoryList(owner: phone)))
        case .forget(let id):
            memory?.forget(id, owner: phone)
            try? await session.send(ServerMessage.memories(memoryList(owner: phone)))
        case .getReady(let chat): await coordinator.prepare(owner: phone, chat: chat)
        case .chatEdits(let edits):
            guard active?.session === session, !edits.isEmpty, edits.count <= 1600 else { return }
            await sendLibrary(edits)
        case .historyRequest(let known):
            guard let active, active.session === session, known.count <= 400, historyConnection != active.id else { return }
            historyConnection = active.id
            knownTurns = Set(known)
            await refreshHistory()
        case .desk(let id, let request):
            guard let connection = active?.id, !privateMode, !revoked.contains(phone),
                  let snapshot = await desk?(phone, request), active?.id == connection,
                  !privateMode, !revoked.contains(phone) else { return }
            try? await session.send(ServerMessage.desk(id, snapshot))
        case .exchange(let token, let request):
            guard let connection = active?.id, !privateMode, !revoked.contains(phone) else { return }
            let reply: ExchangeResult
            switch request {
            case .readText, .writeText:
                reply = await MainActor.run { [weak self] in
                    guard self != nil else { return .failure("Disconnected") }
                    return SharedAccess.clipboard(request, phone: phone)
                }
            default:
                reply = exchange.handle(request, phone: phone, session: connection, token: token)
            }
            guard connection == active?.id, !privateMode, !revoked.contains(phone) else { return }
            try? await session.send(ServerMessage.exchange(token, reply))
        case .jobAlerts(let token, let sandbox):
            alerts[phone] = provider == nil ? nil : token.flatMap { JobAlertDestination(token: $0, sandbox: sandbox) }
            try? await session.send(ServerMessage.jobAlertsReady(alerts[phone] != nil))
        case .ping: try? await session.send(ServerMessage.pong)
        case .pairRequest:   // already paired (e.g. the app was reinstalled): just confirm
            try? await session.send(ServerMessage.pairResult(accepted: true, macName: macName))
        case .screenStart, .screenStop, .videoAck, .control, .input:
            if case .screenStart = m { stoppedByMac.remove(phone) }   // the phone user asked explicitly
            await routeScreen(m, session: session)
        case .screenResume(let displayId, let maxWidth):
            if stoppedByMac.contains(phone) { await pushStatus(); return }
            await routeScreen(.screenStart(displayId: displayId, maxWidth: maxWidth), session: session)
        }
    }

    /// Screen viewing and control.
    private func routeScreen(_ m: ClientMessage, session: SecureSession) async {
        guard let screen else { try? await session.send(ServerMessage.error(message: "Screen sharing isn't available on this Mac.")); return }
        switch m {
        case .screenStart(let displayId, let maxWidth):
            controlling = false   // control is off every time viewing starts
            screenGeneration += 1
            let gen = screenGeneration
            do {
                try await screen.start(displayId: displayId, maxWidth: min(max(maxWidth, 320), 2560),
                                       send: { f in try? await session.send(f) },
                                       format: { msg in try? await session.send(msg) })
                // Stopped, revoked or replaced while starting: undo it.
                if gen != screenGeneration || active?.session !== session { await screen.stop() }
            } catch {
                try? await session.send(ServerMessage.error(message: "Couldn't share the screen. On the Mac, give Tether Screen Recording permission (menu bar → Permissions…)."))
            }
            await pushStatus()
        case .screenStop:
            await stopScreen()
        case .videoAck(let seq):
            await screen.ack(seq)
        case .control(let enabled):
            // Control only while the phone is actually viewing, and only when asked for each time.
            let viewing = await screen.isViewing
            controlling = enabled && viewing
            if !controlling { await injector?.releaseAll() }
            await pushStatus()
        case .input(let e):
            guard controlling, let injector, let display = await screen.viewedDisplay else { return }
            await injector.inject(e, display: display)
        default:
            break
        }
    }

    public static func describe(_ e: CoordinatorError, _ backend: Backend) -> String {
        switch e {
        case .privateMode: return "Private mode is on. Resume in the Tether menu on your Mac."
        case .busy: return backend == .mac ? "Your Mac is still doing your last request. Wait for it, or stop it first."
            : "That folder already has a job running, or three are running. Wait for one, or stop it first."
        case .folderNotAllowed: return "That folder isn't on the Mac's allowed list. Add it from the Tether menu on the Mac."
        case .unknownBackend:
            switch backend {
            case .mac: return "Tether isn't set up on this Mac."
            case .claudeCode: return "Claude Code isn't set up on this Mac."
            case .codex: return "Codex isn't set up on this Mac."
            }
        }
    }
}

