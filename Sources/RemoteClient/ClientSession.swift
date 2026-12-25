import Foundation
import Observation
@preconcurrency import Network
import RemoteCore
import RemoteTransport

public enum ConnectionState: Equatable, Sendable {
    case connected, unreachable, needsSetup

    public var label: String {
        switch self {
        case .connected: return "Connected"
        case .unreachable: return "Mac not reachable"
        case .needsSetup: return "Needs setup on Mac"
        }
    }
}

public enum PairingError: Error, Equatable { case noReply, unreachable }

/// The phone's connection to its Mac: pairing, requests, answers, and automatic reconnects that resume a running request.
@MainActor @Observable
public final class ClientSession {
    public private(set) var state: ConnectionState = .unreachable
    public private(set) var status: HelperStatus?
    public private(set) var historySyncEnabled: Bool?
    public private(set) var lastError: String?
    /// The last week, as the Mac last reported it.
    public private(set) var usage: UsageReport?
    /// What the Mac remembers about the person, as it last reported it.
    public private(set) var memories: [MemoryFact]?
    public private(set) var mac: PairedMac?
    public private(set) var lastSeen: Date?
    /// Swap histories synchronously before any replay requests are sent.
    @ObservationIgnored public var willSelect: ((PairedMac) throws -> Void)?

    @ObservationIgnored private let identity: IdentityKey
    @ObservationIgnored private let macs: PairedMacStore
    @ObservationIgnored public let store: ConversationStore
    @ObservationIgnored private var session: SecureSession?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var wantConnected = false
    /// Bumped on every disconnect; a connection attempt that finishes under an old generation is thrown away.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var videoContinuation: AsyncStream<Frame>.Continuation?
    /// What the open screen view asked for, so viewing resumes after a reconnect.
    @ObservationIgnored private var viewing: (displayId: UInt32?, maxWidth: Int)?
    /// The Mac's own Stop ended viewing; it isn't restarted until the phone user asks again.
    public private(set) var viewingStoppedByMac = false
    @ObservationIgnored private var lastStatusViewing = false
    @ObservationIgnored public var onMessage: ((ServerMessage) -> Void)?
    @ObservationIgnored private let pingInterval: Double
    @ObservationIgnored private var lastHeard = Date()

    public init(identity: IdentityKey, macs: PairedMacStore, store: ConversationStore, pingInterval: Double = 5) {
        self.identity = identity; self.macs = macs; self.store = store; self.pingInterval = pingInterval
    }

    /// A new stream of video frames (and video formats) for one screen view. Each viewer gets its own,
    /// because a finished or cancelled stream can't be listened to again.
    public func makeVideoStream() -> AsyncStream<Frame> {
        videoContinuation?.finish()
        let (s, c) = AsyncStream.makeStream(of: Frame.self, bufferingPolicy: .bufferingNewest(8))
        videoContinuation = c
        return s
    }

    public func startViewing(displayId: UInt32?, maxWidth: Int) async {
        viewing = (displayId, maxWidth)
        viewingStoppedByMac = false
        await send(.screenStart(displayId: displayId, maxWidth: maxWidth))
    }

    public func stopViewing() async {
        viewing = nil
        await send(.screenStop)
    }

    // MARK: Pairing

    /// Pairs with the Mac in the QR code. On success the Mac is saved and the session stays connected.
    public func pair(with payload: PairingPayload, deviceName: String, patience: Double = 25) async throws -> Bool {
        disconnect()
        let gen = generation
        // Pairing is only ever direct, on your own network: a link can't send the phone through a relay.
        // The Mac says where its relay is once they're paired (learnRelay).
        // Keep trying for a while: iOS refuses connections until you answer its local network question.
        let deadline = Date().addingTimeInterval(patience)
        var connected: SecureSession?
        while connected == nil {
            do { connected = try await Self.dial(host: payload.host, port: payload.port, relay: nil, macKey: payload.macKey, identity: identity) } catch {
                if error is CryptoError { throw error }   // it answered, but it isn't the Mac in the code
                guard Date() < deadline, gen == generation else { throw PairingError.unreachable }
                try await Task.sleep(for: .seconds(1))
            }
        }
        let s = connected!
        try await s.send(ClientMessage.pairRequest(deviceName: deviceName, code: payload.code))
        // A Mac that already knows this phone sends its status first, then confirms.
        var early: [Frame] = []
        var result: (Bool, String)?
        for _ in 0..<8 {
            let frame = try await s.receive()
            if case .json(let d) = frame, case .pairResult(let ok, let name) = try WireCodec.decode(ServerMessage.self, from: d) {
                result = (ok, name); break
            }
            early.append(frame)
        }
        guard let (ok, name) = result else { s.close(); throw PairingError.noReply }
        guard ok else { s.close(); return false }
        guard gen == generation else { s.close(); return false }   // disconnected meanwhile
        let m = PairedMac(id: payload.macKey, name: name, host: payload.host, port: payload.port)
        do { try select(m) } catch { s.close(); throw error }
        macs.save(m)
        macs.select(m)
        wantConnected = true
        adopt(s)
        early.forEach(handle)
        return true
    }

    // MARK: Connection

    private func select(_ m: PairedMac) throws {
        if mac?.id != m.id {
            try willSelect?(m)
            if willSelect == nil, mac != nil { store.clearAll() }
            lastSeen = macs.lastSeen(m)
            usage = nil
            memories = nil
            lastError = nil
            viewingStoppedByMac = false
            videoContinuation?.finish()
            videoContinuation = nil
        }
        mac = m
    }

    @discardableResult public func connect(to m: PairedMac) -> Bool {
        if mac?.id != m.id || (session != nil && session?.peerIdentity != m.id) { disconnect() }
        do { try select(m) } catch {
            lastError = "Couldn’t open this Mac’s saved chats."
            return false
        }
        macs.select(m)
        wantConnected = true
        if session == nil { reconnect(after: 0) }
        return true
    }

    public func disconnect() {
        generation += 1
        historySyncEnabled = nil
        viewing = nil
        wantConnected = false
        loop?.cancel(); loop = nil
        session?.close(); session = nil
        state = .unreachable
        status = nil
    }

    /// Unpairing: drop the connection and the Mac itself, so the app goes back to pairing.
    public func forget() {
        disconnect()
        mac = nil
        memories = nil
        usage = nil
        lastSeen = nil
        lastError = nil
        videoContinuation?.finish()
        videoContinuation = nil
    }

    /// Closes the socket as if the network dropped (tests only); the session reconnects by itself.
    public func dropConnectionForTesting() { session?.close() }

    private func reconnect(after delay: Double) {
        loop?.cancel()
        let gen = generation
        loop = Task { [weak self] in
            var wait = delay
            while let self, self.wantConnected, !Task.isCancelled {
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                guard !Task.isCancelled, gen == self.generation, let m = self.mac, self.wantConnected else { return }
                do {
                    let s = try await Self.dial(host: m.host, port: m.port, relay: m.relay, macKey: m.id, identity: self.identity)
                    guard !Task.isCancelled, gen == self.generation, self.wantConnected, self.mac?.id == m.id else { s.close(); return }
                    self.adopt(s)
                    return
                } catch {
                    guard !Task.isCancelled, gen == self.generation else { return }
                    self.state = .unreachable
                    wait = min(max(wait * 2, 1), 15)
                }
            }
        }
    }

    /// Home Wi-Fi first. If nothing there proves quickly that it's this Mac, through the relay, if it has one:
    /// on another network the home address can be silent, or even belong to someone else's Mac.
    static func dial(host: String, port: UInt16, relay: String?, macKey: Data, identity: IdentityKey) async throws -> SecureSession {
        let away = relay.flatMap(RelayURL.check)
        let patience: Double = away == nil ? 8 : 3
        do {
            return try await prove(WebSocketConnection.connect(host: host, port: port, timeout: patience), macKey, identity, within: patience)
        } catch {
            guard let away else { throw error }
            return try await prove(RelayDial.connect(relay: away, macKey: macKey), macKey, identity, within: 12)
        }
    }

    /// The handshake, with a deadline: something that accepts the connection and then says nothing mustn't hold the phone up.
    private static func prove(_ c: WebSocketConnection, _ macKey: Data, _ identity: IdentityKey, within seconds: Double) async throws -> SecureSession {
        let deadline = Task { try await Task.sleep(for: .seconds(seconds)); c.close() }   // closing is what ends a waiting read
        defer { deadline.cancel() }
        return try await SecureSession.open(c, identity: identity, expectedServerKey: macKey)
    }

    /// The Mac says where its relay is (or that it has none); keep that with the saved Mac.
    private func learnRelay(_ relay: String?) {
        let clean = relay.flatMap(RelayURL.check)?.absoluteString
        guard var m = mac, m.relay != clean, relay == nil || clean != nil else { return }
        m.relay = clean
        mac = m
        if macs.macs.contains(where: { $0.id == m.id }) { macs.save(m) }
    }

    /// Wake a stalled connection promptly without reissuing any commands.
    public func checkConnection() {
        guard wantConnected, mac != nil else { return }
        guard let s = session else { reconnect(after: 0); return }
        Task { [weak self] in
            let started = Date()
            do { try await s.send(ClientMessage.ping) } catch { s.close(); return }
            try? await Task.sleep(for: .seconds(4))
            guard let self, self.session === s, self.lastHeard < started else { return }
            s.close()
        }
    }

    public func pushEdits(_ edits: [ChatChange]) {
        guard let s = session, historySyncEnabled == true, !edits.isEmpty else { return }
        // Capture this socket so switching Macs cannot send an edit to a different peer.
        Task {
            do { try await s.send(ClientMessage.chatEdits(edits)) }
            catch { s.close() }
        }
    }

    private func adopt(_ s: SecureSession) {
        historySyncEnabled = nil
        session = s
        lastStatusViewing = false
        state = .connected
        lastError = nil
        let resuming = store.running.map { ($0, store.lastSeq(for: $0)) }
        let interval = pingInterval
        lastHeard = Date()
        lastSeen = lastHeard
        if let mac { macs.seen(mac, at: lastHeard) }
        let pinger = Task { [weak self] in   // tells the Mac we're still here, and notices when it isn't
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                if Task.isCancelled { return }
                // It answers every ping. Several unanswered: we left the Wi-Fi or it fell asleep, so find another way.
                if let self, self.session === s, Date().timeIntervalSince(self.lastHeard) > interval * 3.5 { s.close(); return }
                do { try await s.send(ClientMessage.ping) } catch { s.close(); return }
            }
        }
        let known = Array(store.cards.suffix(400).map(\.id))
        let resumeViewing = viewing
        loop = Task { [weak self] in
            for (id, after) in resuming { try? await s.send(ClientMessage.resume(id: id, afterSeq: after)) }
            if let v = resumeViewing { try? await s.send(ClientMessage.screenResume(displayId: v.displayId, maxWidth: v.maxWidth)) }
            try? await s.send(ClientMessage.historyRequest(known: known))
            while true {
                guard let frame = try? await s.receive() else { break }
                guard let self, self.session === s, !Task.isCancelled else { break }
                self.lastHeard = Date()
                if let mac = self.mac, self.lastHeard.timeIntervalSince(self.lastSeen ?? .distantPast) >= 60 {
                    self.lastSeen = self.lastHeard
                    self.macs.seen(mac, at: self.lastHeard)
                }
                self.handle(frame)
            }
            pinger.cancel()
            guard let self, self.session === s else { return }
            self.lastSeen = self.lastHeard
            if let mac = self.mac { self.macs.seen(mac, at: self.lastHeard) }
            self.session = nil
            self.historySyncEnabled = nil
            self.state = .unreachable
            self.status = nil
            if self.wantConnected { self.reconnect(after: 1) }
        }
    }

    private func handle(_ frame: Frame) {
        switch frame {
        case .video: videoContinuation?.yield(frame)
        case .json(let d):
            guard let m = try? WireCodec.decode(ServerMessage.self, from: d) else { return }
            switch m {
            case .status(let st):
                // Viewing was on and the Mac turned it off on this connection: the Mac user pressed Stop.
                if st.screenStoppedByMac || (lastStatusViewing && !st.viewing && viewing != nil) { viewing = nil; viewingStoppedByMac = st.screenStoppedByMac || viewingStoppedByMac || lastStatusViewing }
                lastStatusViewing = st.viewing
                status = st
                learnRelay(st.relay)
                state = st.macReady || st.availableBackends.contains(where: { $0 != .mac }) ? .connected : .needsSetup
            case .error(let message):
                lastError = message
            case .replaced:
                viewing = nil
                lastError = "Another device is using this Mac."
                wantConnected = false   // don't fight the other device for the connection
                session?.close(); session = nil
                state = .unreachable; status = nil
            case .usage(let r): usage = r
            case .memories(let m): memories = m
            case .chatLibrary(let enabled, let edits):
                guard edits.count <= 1600 else { return }
                let initial = historySyncEnabled != true
                historySyncEnabled = enabled
                if enabled {
                    store.mergeChanges(edits)
                    if initial {
                        let received = Set(edits.map(\.id))
                        let conversations = Set(store.cards.suffix(400).filter { $0.backend == .mac }.compactMap(\.chat))
                        pushEdits(store.changes.filter { conversations.contains($0.chat) && !received.contains($0.id) })
                    }
                }
            case .historyTurns(let turns):
                if turns.count <= 400, let mac { store.mergeHistory(turns, from: mac.name) }
            case .sharedChat(let turns):
                guard (1...20).contains(turns.count),
                      turns.allSatisfy({ $0.question.utf8.count + $0.answer.utf8.count <= 16000 }) else { return }
                let chat = UUID()
                for turn in turns {
                    let id = UUID()
                    store.addPending(id: id, text: turn.question, backend: .mac, chat: chat, from: mac?.name)
                    store.apply(.answer(id: id, seq: 1, text: turn.answer, status: .done))
                }
            case .desk, .exchange, .pong, .pairResult: break
            default: store.apply(m)
            }
            if case .videoFormat = m { videoContinuation?.yield(frame) }
            onMessage?(m)
        }
    }

    // MARK: Requests

    @discardableResult public func ask(_ text: String, backend: Backend, folder: String?, spoken: Bool = false) async -> UUID? {
        await submit(id: UUID(), text: text, backend: backend, folder: folder, spoken: spoken)
    }

    private func submit(id: UUID, text: String, backend: Backend, folder: String?, spoken: Bool) async -> UUID? {
        store.addPending(id: id, text: text, backend: backend, folder: folder)
        guard session != nil else { store.fail(id: id, message: "Mac not reachable"); return nil }
        await send(.ask(id: id, text: text, backend: backend, folder: folder, chat: store.currentChat, spoken: spoken ? true : nil))
        return id
    }

    /// Asks and waits for the answer (for Siri and Shortcuts). Returns the card as it stands at the timeout.
    public func askAndWait(_ text: String, backend: Backend, folder: String?, timeout: Double) async -> RequestCard? {
        let id = UUID()
        // An offline submission still creates a failed card. Return that exact card to Shortcuts.
        _ = await submit(id: id, text: text, backend: backend, folder: folder, spoken: false)
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            guard !Task.isCancelled, let c = store.cards.first(where: { $0.id == id }) else { return nil }
            if c.status != nil || c.question != nil { return c }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return store.cards.first { $0.id == id }
    }

    public func answer(_ id: UUID, questionId: String, value: String) async {
        await send(.answer(id: id, questionId: questionId, value: value))
    }

    public func cancel(_ id: UUID) async { await send(.cancel(id: id)) }

    public func send(_ m: ClientMessage) async {
        guard let s = session, s.peerIdentity == mac?.id else { return }
        do { try await s.send(m) } catch { s.close() }
    }
}
