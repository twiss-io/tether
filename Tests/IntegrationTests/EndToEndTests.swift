import Foundation
import Testing
import RemoteCore
@testable import HelperCore
import RemoteTransport
@testable import RemoteClient

/// Backend for end-to-end tests: one step, optional pause, optional confirm, then an answer.
final class E2EBackend: AgentBackend, @unchecked Sendable {
    let kind = Backend.mac
    let lock = NSLock()
    var gate: CheckedContinuation<Void, Never>?
    var answers: [String: CheckedContinuation<String, Never>] = [:]
    let pause: Bool, confirm: Bool
    init(pause: Bool = false, confirm: Bool = false) { self.pause = pause; self.confirm = confirm }
    func isAvailable() async -> Bool { true }
    private var _runs = 0
    var runs: Int { lock.withLock { _runs } }
    func run(_ r: AgentRequest) -> AsyncThrowingStream<AgentEvent, Error> {
        lock.withLock { _runs += 1 }
        return AsyncThrowingStream { c in
            Task {
                c.yield(.step("Working"))
                if pause { await withCheckedContinuation { g in lock.withLock { gate = g } } }
                if confirm {
                    c.yield(.question(id: "q1", kind: .confirm, text: "Allow?", detail: r.spoken ? nil : "rm x", options: []))
                    let v = await withCheckedContinuation { a in lock.withLock { answers["q1"] = a } }
                    c.yield(.questionClosed(id: "q1", outcome: v == "y" ? "Allowed" : "Denied"))
                }
                c.yield(.finished(text: "All done", status: .done)); c.finish()
            }
        }
    }
    func release() { lock.withLock { let g = gate; gate = nil; return g }?.resume() }
    var paused: Bool { lock.withLock { gate != nil } }
    func answer(id: UUID, questionId: String, value: String) async { lock.withLock { answers.removeValue(forKey: questionId) }?.resume(returning: value) }
    func cancel(id: UUID) async {}
}

struct Shot: Screenshotting { func captureMainDisplayJPEG(width: Int, quality: Double) async throws -> Data { Data([7]) } }

@MainActor
func makeHelper(_ backend: E2EBackend, name: String = "Test Mac", idleTimeout: Double = 20,
                screen: (any ScreenService)? = nil) async throws -> (HelperServer, PairingPayload) {
    let id = IdentityKey.generate()
    let devices = PairedDeviceStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("d-\(UUID()).json"))
    let pairing = PairingController(store: devices, approve: { _ in true })
    let coordinator = RequestCoordinator(backends: [.mac: backend], screenshots: Shot(),
                                         folders: FolderAllowlist(url: FileManager.default.temporaryDirectory.appendingPathComponent("f-\(UUID()).json")))
    let server = HelperServer(identity: id, macName: name, coordinator: coordinator, devices: devices, pairing: pairing,
                              screen: screen, injector: nil,
                              statusProvider: { HelperStatus(macName: name, macReady: true,
                                                             availableBackends: [.mac], folders: [], busyRequestId: nil, displays: [],
                                                             viewing: false, controlling: false) },
                              idleTimeout: idleTimeout)
    let port = try await server.start(port: nil, advertise: false)
    return (server, pairing.open(macName: name, host: "127.0.0.1", port: port, macKey: id.publicKeyData))
}

@MainActor
func eventually(_ timeout: Double = 5, _ cond: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while Date() < end { if cond() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
    return cond()
}

@MainActor @Test(.timeLimit(.minutes(1))) func pairAskAnswerEndToEnd() async throws {
    let backend = E2EBackend(confirm: true)
    let (server, payload) = try await makeHelper(backend)
    let macs = PairedMacStore(defaults: UserDefaults(suiteName: "e2e-\(UUID())")!)
    let store = ConversationStore()
    let session = ClientSession(identity: .generate(), macs: macs, store: store)
    #expect(try await session.pair(with: payload, deviceName: "Test Phone"))
    #expect(macs.macs.first?.name == "Test Mac")
    #expect(await eventually { session.state == .connected && session.status?.macName == "Test Mac" })
    await session.ask("move x to trash", backend: .mac, folder: nil)
    #expect(await eventually { store.cards.first?.question != nil })
    let card = store.cards[0]
    await session.answer(card.id, questionId: card.question!.id, value: "y")
    #expect(await eventually { store.cards[0].screenshot != nil })
    #expect(store.cards[0].steps == ["Working"])
    #expect(store.cards[0].answer == "All done")
    #expect(store.cards[0].closedNote == "Allowed")
    session.disconnect()
    await server.stop()
}

@MainActor @Test(.timeLimit(.minutes(1))) func resumeAfterDisconnect() async throws {
    let backend = E2EBackend(pause: true)
    let (server, payload) = try await makeHelper(backend)
    let store = ConversationStore()
    let session = ClientSession(identity: .generate(), macs: PairedMacStore(defaults: UserDefaults(suiteName: "e2e-\(UUID())")!), store: store)
    #expect(try await session.pair(with: payload, deviceName: "Phone"))
    await session.ask("slow thing", backend: .mac, folder: nil)
    #expect(await eventually { store.cards.first?.steps == ["Working"] && backend.paused })
    session.dropConnectionForTesting()
    #expect(await eventually { session.state == .unreachable })
    backend.release()                                    // finishes while the phone is away
    #expect(await eventually(10) { store.cards[0].screenshot != nil })
    #expect(session.state == .connected)
    #expect(store.cards[0].steps == ["Working"])          // no duplicates after replay
    #expect(store.cards[0].answer == "All done")
    session.disconnect()
    await server.stop()
}

@MainActor @Test(.timeLimit(.minutes(1))) func wrongCodeIsRefused() async throws {
    let (server, payload) = try await makeHelper(E2EBackend())
    var bad = payload; bad.code = "nope"
    let macs = PairedMacStore(defaults: UserDefaults(suiteName: "e2e-\(UUID())")!)
    let session = ClientSession(identity: .generate(), macs: macs, store: ConversationStore())
    #expect(try await session.pair(with: bad, deviceName: "Phone") == false)
    #expect(macs.macs.isEmpty)
    await server.stop()
}

@MainActor @Test(.timeLimit(.minutes(1))) func switchingMacsConnectsToTheNewOne() async throws {
    let backendA = E2EBackend(), backendB = E2EBackend()
    let (serverA, payloadA) = try await makeHelper(backendA)
    let (serverB, payloadB) = try await makeHelper(backendB, name: "Mac B")
    let macs = PairedMacStore(defaults: UserDefaults(suiteName: "e2e-\(UUID())")!)
    let session = ClientSession(identity: .generate(), macs: macs, store: ConversationStore())
    #expect(try await session.pair(with: payloadA, deviceName: "Phone"))
    #expect(await eventually { session.status?.macName == "Test Mac" })
    #expect(try await session.pair(with: payloadB, deviceName: "Phone"))
    let b = macs.macs.first { $0.name == "Mac B" }!
    let a = macs.macs.first { $0.name == "Test Mac" }!
    session.connect(to: a)
    #expect(await eventually { session.status?.macName == "Test Mac" })
    await session.ask("on A", backend: .mac, folder: nil)
    #expect(await eventually { backendA.runs == 1 })
    #expect(backendB.runs == 0)
    session.connect(to: b)
    #expect(await eventually { session.status?.macName == "Mac B" })
    session.disconnect()
    await serverA.stop(); await serverB.stop()
}

@MainActor @Test(.timeLimit(.minutes(1))) func disconnectWhileConnectingStaysDisconnected() async throws {
    // A Mac that answers the handshake slowly.
    let macId = IdentityKey.generate()
    let ws = try WebSocketServer(port: nil, bonjourName: nil)
    let port = try await ws.port
    Task { for await c in ws.newConnections { try? await Task.sleep(for: .milliseconds(400)); _ = try? await SecureSession.accept(c, identity: macId) } }
    let session = ClientSession(identity: .generate(), macs: PairedMacStore(defaults: UserDefaults(suiteName: "e2e-\(UUID())")!), store: ConversationStore())
    session.connect(to: PairedMac(id: macId.publicKeyData, name: "Slow", host: "127.0.0.1", port: port))
    try await Task.sleep(for: .milliseconds(150))
    session.disconnect()
    try await Task.sleep(for: .milliseconds(800))
    #expect(session.state == .unreachable)
    ws.stop()
}

@MainActor @Test(.timeLimit(.minutes(1))) func statusIsClearedWhenTheConnectionGoes() async throws {
    let (server, payload) = try await makeHelper(E2EBackend())
    let session = ClientSession(identity: .generate(), macs: PairedMacStore(defaults: UserDefaults(suiteName: "e2e-\(UUID())")!), store: ConversationStore())
    #expect(try await session.pair(with: payload, deviceName: "Phone"))
    #expect(await eventually { session.status != nil })
    session.disconnect()
    #expect(session.status == nil)
    await server.stop()
}

@MainActor @Test(.timeLimit(.minutes(1))) func phoneKeepsTheConnectionAlive() async throws {
    let (server, payload) = try await makeHelper(E2EBackend(), idleTimeout: 0.8)
    let session = ClientSession(identity: .generate(), macs: PairedMacStore(defaults: UserDefaults(suiteName: "e2e-\(UUID())")!), store: ConversationStore(),
                                pingInterval: 0.2)
    #expect(try await session.pair(with: payload, deviceName: "Phone"))
    try await Task.sleep(for: .seconds(2))
    #expect(session.state == .connected)
    session.disconnect()
    await server.stop()
}

@MainActor @Test(.timeLimit(.minutes(1))) func pairingAgainWhenAlreadyPairedSucceeds() async throws {
    let (server, payload) = try await makeHelper(E2EBackend())
    let phone = IdentityKey.generate()
    let first = ClientSession(identity: phone, macs: PairedMacStore(defaults: UserDefaults(suiteName: "e2e-\(UUID())")!), store: ConversationStore())
    #expect(try await first.pair(with: payload, deviceName: "Phone"))
    first.disconnect()
    // Same phone identity (kept in the Keychain), app data wiped, a new code scanned.
    let pairing2 = await server.pairingForTests
    let payload2 = pairing2.open(macName: "Test Mac", host: payload.host, port: payload.port, macKey: payload.macKey)
    let again = ClientSession(identity: phone, macs: PairedMacStore(defaults: UserDefaults(suiteName: "e2e-\(UUID())")!), store: ConversationStore())
    #expect(try await again.pair(with: payload2, deviceName: "Phone"))
    #expect(await eventually { again.state == .connected && again.status != nil })
    again.disconnect()
    await server.stop()
}

/// Sends a format and a keyframe every time viewing starts.
actor FramesScreen: ScreenService {
    var starts = 0
    var viewing = false
    func displays() async -> [DisplayInfo] { [] }
    func start(displayId: UInt32?, maxWidth: Int, send: @escaping @Sendable (Frame) async -> Void,
               format: @escaping @Sendable (ServerMessage) async -> Void) async throws {
        starts += 1; viewing = true
        await format(.videoFormat(width: 16, height: 10, parameterSets: [Data([0x67]), Data([0x68])]))
        await send(.video(VideoFrame(seq: 1, isKeyframe: true, ptsMicros: 0, data: Data([0, 0, 0, 1, 0x65]))))
    }
    func stop() async { viewing = false }
    func ack(_ seq: UInt32) async {}
    var isViewing: Bool { viewing }
    var viewedDisplay: DisplayInfo? { nil }
}

/// The first video frame from a fresh viewer stream.
@MainActor func firstVideoFrame(_ session: ClientSession) async -> Bool {
    let stream = session.makeVideoStream()
    let t = Task { for await f in stream { if case .video = f { return true } }; return false }
    let timeout = Task { try? await Task.sleep(for: .seconds(5)); t.cancel() }
    let got = await t.value
    timeout.cancel()
    return got
}

@MainActor @Test(.timeLimit(.minutes(1))) func theScreenCanBeOpenedAgain() async throws {
    let screen = FramesScreen()
    let (server, payload) = try await makeHelper(E2EBackend(), screen: screen)
    let session = ClientSession(identity: .generate(), macs: PairedMacStore(defaults: UserDefaults(suiteName: "e2e-\(UUID())")!), store: ConversationStore())
    #expect(try await session.pair(with: payload, deviceName: "Phone"))
    for _ in 0..<2 {   // open, close, open again
        async let got = firstVideoFrame(session)
        try await Task.sleep(for: .milliseconds(50))
        await session.startViewing(displayId: nil, maxWidth: 1200)
        #expect(await got)
        await session.stopViewing()
    }
    session.disconnect()
    await server.stop()
}

@MainActor @Test(.timeLimit(.minutes(1))) func viewingResumesAfterAReconnect() async throws {
    let screen = FramesScreen()
    let (server, payload) = try await makeHelper(E2EBackend(), screen: screen)
    let session = ClientSession(identity: .generate(), macs: PairedMacStore(defaults: UserDefaults(suiteName: "e2e-\(UUID())")!), store: ConversationStore())
    #expect(try await session.pair(with: payload, deviceName: "Phone"))
    await session.startViewing(displayId: nil, maxWidth: 1200)
    #expect(await eventually { session.status?.viewing == true })
    session.dropConnectionForTesting()
    var restarted = false
    for _ in 0..<500 { if await screen.starts >= 2 { restarted = true; break }; try await Task.sleep(for: .milliseconds(20)) }
    #expect(restarted)
    session.disconnect()
    await server.stop()
}

@MainActor @Test(.timeLimit(.minutes(1))) func beingReplacedStopsReconnecting() async throws {
    let (server, payload) = try await makeHelper(E2EBackend())
    let macs = PairedMacStore(defaults: UserDefaults(suiteName: "e2e-\(UUID())")!)
    let one = ClientSession(identity: .generate(), macs: macs, store: ConversationStore())
    #expect(try await one.pair(with: payload, deviceName: "iPhone"))
    let pairing = await server.pairingForTests
    let p2 = pairing.open(macName: "Test Mac", host: payload.host, port: payload.port, macKey: payload.macKey)
    let two = ClientSession(identity: .generate(), macs: PairedMacStore(defaults: UserDefaults(suiteName: "e2e-\(UUID())")!), store: ConversationStore())
    #expect(try await two.pair(with: p2, deviceName: "iPad"))
    #expect(await eventually { one.state == .unreachable && one.lastError == "Another device is using this Mac." })
    try await Task.sleep(for: .seconds(2))
    #expect(two.state == .connected)                       // no tug-of-war
    one.disconnect(); two.disconnect()
    await server.stop()
}


@MainActor @Test(.timeLimit(.minutes(1))) func stopOnTheMacSticksAcrossReconnects() async throws {
    let screen = FramesScreen()
    let (server, payload) = try await makeHelper(E2EBackend(), screen: screen)
    let session = ClientSession(identity: .generate(), macs: PairedMacStore(defaults: UserDefaults(suiteName: "e2e-\(UUID())")!), store: ConversationStore())
    #expect(try await session.pair(with: payload, deviceName: "Phone"))
    await session.startViewing(displayId: nil, maxWidth: 1200)
    #expect(await eventually { session.status?.viewing == true })
    await server.stopScreen(byMacUser: true)                    // the Mac user presses Stop
    #expect(await eventually { session.status?.viewing == false && session.viewingStoppedByMac })
    session.dropConnectionForTesting()
    #expect(await eventually(10) { session.state == .connected && session.status != nil })
    try await Task.sleep(for: .milliseconds(500))
    #expect(await screen.starts == 1)                           // not restarted behind the Mac user's back
    session.disconnect()
    await server.stop()
}

/// Walking out of Wi-Fi range doesn't close the connection, it just goes quiet. The phone has to notice by itself.
@MainActor @Test(.timeLimit(.minutes(1))) func aMacThatGoesSilentIsNoticed() async throws {
    let id = IdentityKey.generate()
    let listener = try WebSocketServer(port: nil, bonjourName: nil)
    defer { listener.stop() }
    let mac = Task {
        for await c in listener.newConnections {
            let s = try await SecureSession.accept(c, identity: id)
            _ = try await s.receive()
            try await s.send(ServerMessage.pairResult(accepted: true, macName: "Quiet Mac"))
            while true { _ = try await s.receive() }       // reads, never answers again
        }
    }
    defer { mac.cancel() }
    let session = ClientSession(identity: .generate(), macs: PairedMacStore(defaults: UserDefaults(suiteName: "e2e-\(UUID())")!),
                                store: ConversationStore(), pingInterval: 0.2)
    let payload = PairingPayload(macName: "Quiet Mac", host: "127.0.0.1", port: try await listener.port, macKey: id.publicKeyData, code: "c")
    #expect(try await session.pair(with: payload, deviceName: "Phone"))
    #expect(session.state == .connected)
    #expect(await eventually(4) { session.state != .connected })
    session.disconnect()
}

/// The real Freefall, when FREEFALL_TEST_BIN points at it: offline demo AI, nothing clicked.
@Test(.timeLimit(.minutes(2))) func theRealFreefallTakesARequest() async throws {
    let installed = ProcessInfo.processInfo.environment["FREEFALL_TEST_APP"] != nil ? FreefallInstall.find() : nil
    guard let ff = installed ?? ProcessInfo.processInfo.environment["FREEFALL_TEST_BIN"].map({ FreefallInstall.Command(executable: URL(fileURLWithPath: $0), arguments: []) }) else { return }
    var env = ProcessInfo.processInfo.environment
    env["FREEFALL_PROVIDER"] = "fake:demo"; env["FREEFALL_DECIDER"] = "local"
    let without = await FreefallLink(executable: ff.executable, arguments: ff.arguments, environment: env).run("scroll down", step: { _ in })
    #expect(without == ("Open the Freefall app on your Mac first. It does Freefall's clicking.", .failed))       // its app isn't open
    let link = FreefallLink(executable: ff.executable, arguments: ff.arguments, environment: env, mode: "dry-run")
    let steps = StepLog()
    let began = Date()
    let (text, status) = await link.run("scroll down", step: { s in steps.add(s) })
    print("freefall:", status, text, "steps:", steps.all, String(format: "%.2f s", Date().timeIntervalSince(began)))
    #expect(status == .done)
}

final class StepLog: @unchecked Sendable {
    private let lock = NSLock(); private var items: [String] = []
    func add(_ s: String) { lock.withLock { items.append(s) } }
    var all: [String] { lock.withLock { items } }
}

@MainActor @Test(.timeLimit(.minutes(1))) func handsFreeApprovalEndToEnd() async throws {
    let (server, payload) = try await makeHelper(E2EBackend(confirm: true))
    let store = ConversationStore()
    let macs = PairedMacStore(defaults: UserDefaults(suiteName: "voice-\(UUID())")!)
    let session = ClientSession(identity: .generate(), macs: macs, store: store)
    try #require(try await session.pair(with: payload, deviceName: "Test Phone"))
    var flow = TalkFlow.handsFreePhone
    let request = await session.ask("Continue", backend: .mac, folder: nil, spoken: true)
    let id = try #require(request)
    flow.sent(id)
    try #require(await eventually { store.cards.first?.question != nil })
    #expect(flow.update(store.cards[0]) == [.say("Allow? Shall I?")])
    flow.listening()
    for effect in flow.heard("Go ahead") {
        if case let .answer(request, question, value) = effect {
            await session.answer(request, questionId: question, value: value)
        }
    }
    #expect(await eventually { store.cards.first?.closedNote == "Allowed" })
    session.disconnect()
    await server.stop()
}
