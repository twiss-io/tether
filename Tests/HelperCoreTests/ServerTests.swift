import Foundation
import Testing
import RemoteCore
import RemoteTransport
@testable import HelperCore

struct Harness {
    let server: HelperServer
    let port: UInt16
    let macId: IdentityKey
    let devices: PairedDeviceStore
    let pairing: PairingController
    let coordinator: RequestCoordinator

    static func make(backend: (any AgentBackend)? = nil, screen: (any ScreenService)? = nil,
                     injector: (any InputInjecting)? = nil, approve: Bool = true, handshakeTimeout: Double = 10,
                     idleTimeout: Double = 20, approveDelay: Double = 0, memory: MemoryStore? = nil) async throws -> Harness {
        let macId = IdentityKey.generate()
        let devices = PairedDeviceStore(url: tempFile("devices"))
        let pairing = await PairingController(store: devices, approve: { _ in
            if approveDelay > 0 { try? await Task.sleep(for: .seconds(approveDelay)) }
            return approve
        })
        let b = backend ?? ScriptedBackend([.event(.finished(text: "ok", status: .done))])
        let coordinator = RequestCoordinator(backends: [b.kind: b], screenshots: FakeScreenshots(), folders: FolderAllowlist(url: tempFile("f")))
        let server = HelperServer(identity: macId, macName: "Test Mac", coordinator: coordinator, devices: devices,
                                  pairing: pairing, screen: screen, injector: injector,
                                  statusProvider: { HelperStatus(macName: "Test Mac", macReady: true, availableBackends: [.mac], folders: [],
                                                                 busyRequestId: nil, displays: [], viewing: false, controlling: false) },
                                  handshakeTimeout: handshakeTimeout, idleTimeout: idleTimeout, memory: memory)
        let port = try await server.start(port: nil, advertise: false)
        return Harness(server: server, port: port, macId: macId, devices: devices, pairing: pairing, coordinator: coordinator)
    }

    func connect(_ phone: IdentityKey) async throws -> SecureSession {
        let c = try await WebSocketConnection.connect(host: "127.0.0.1", port: port)
        return try await SecureSession.open(c, identity: phone, expectedServerKey: macId.publicKeyData)
    }

    func pair(_ phone: IdentityKey) async throws -> SecureSession {
        try devices.add(PairedDevice(name: "Phone", publicKey: phone.publicKeyData, pairedAt: Date()))
        return try await connect(phone)
    }
}

/// The next JSON message (video frames are skipped).
func next(_ s: SecureSession) async throws -> ServerMessage {
    while true {
        if case .json(let d) = try await s.receive() { return try WireCodec.decode(ServerMessage.self, from: d) }
    }
}

/// Reads messages until one matches (or throws when the connection closes).
func until(_ s: SecureSession, _ pred: (ServerMessage) -> Bool) async throws -> ServerMessage {
    while true { let m = try await next(s); if pred(m) { return m } }
}

@Test(.timeLimit(.minutes(1))) func unpairedPhoneCanOnlyPair() async throws {
    let h = try await Harness.make()
    let stranger = IdentityKey.generate()
    let s1 = try await h.connect(stranger)
    try await s1.send(ClientMessage.ping)
    await #expect(throws: (any Error).self) { _ = try await next(s1) }

    let payload = await h.pairing.open(macName: "Test Mac", host: "127.0.0.1", port: h.port, macKey: h.macId.publicKeyData)
    let phone = IdentityKey.generate()
    let s2 = try await h.connect(phone)
    try await s2.send(ClientMessage.pairRequest(deviceName: "Alex's iPhone", code: payload.code))
    #expect(try await next(s2) == .pairResult(accepted: true, macName: "Test Mac"))
    guard case .status = try await next(s2) else { Issue.record("expected status after pairing"); return }
    #expect(h.devices.contains(publicKey: phone.publicKeyData))
    #expect(h.devices.name(for: phone.publicKeyData) == "Alex's iPhone")

    let other = IdentityKey.generate()
    let s3 = try await h.connect(other)
    try await s3.send(ClientMessage.pairRequest(deviceName: "Other", code: payload.code))   // code already used
    #expect(try await next(s3) == .pairResult(accepted: false, macName: "Test Mac"))
    #expect(!h.devices.contains(publicKey: other.publicKeyData))
    await h.server.stop()
}

@Test(.timeLimit(.minutes(1))) func macUserCanRefusePairing() async throws {
    let h = try await Harness.make(approve: false)
    let payload = await h.pairing.open(macName: "Test Mac", host: "127.0.0.1", port: h.port, macKey: h.macId.publicKeyData)
    let phone = IdentityKey.generate()
    let s = try await h.connect(phone)
    try await s.send(ClientMessage.pairRequest(deviceName: "Phone", code: payload.code))
    #expect(try await next(s) == .pairResult(accepted: false, macName: "Test Mac"))
    #expect(!h.devices.contains(publicKey: phone.publicKeyData))
    await h.server.stop()
}

@Test(.timeLimit(.minutes(1))) func pairedPhoneGetsStatusFirst() async throws {
    let h = try await Harness.make()
    let s = try await h.pair(.generate())
    guard case .status(let st) = try await next(s) else { Issue.record("expected status"); return }
    #expect(st.macName == "Test Mac")
    try await s.send(ClientMessage.ping)
    #expect(try await next(s) == .pong)
    await h.server.stop()
}

@Test(.timeLimit(.minutes(1))) func revokedPhoneIsCutOff() async throws {
    let h = try await Harness.make()
    let phone = IdentityKey.generate()
    let s = try await h.pair(phone)
    _ = try await next(s)
    try h.devices.remove(publicKey: phone.publicKeyData)
    await h.server.disconnect(publicKey: phone.publicKeyData)
    await #expect(throws: (any Error).self) { try await s.send(ClientMessage.ping); _ = try await next(s) }
    await #expect(throws: (any Error).self) { let again = try await h.connect(phone); try await again.send(ClientMessage.ping); _ = try await next(again) }
    await h.server.stop()
}

@Test(.timeLimit(.minutes(1))) func askFlowsThroughTheServer() async throws {
    let b = ScriptedBackend([.event(.step("Opening")), .event(.finished(text: "Done", status: .done))])
    let h = try await Harness.make(backend: b)
    let s = try await h.pair(.generate())
    _ = try await next(s)
    let id = UUID()
    try await s.send(ClientMessage.ask(id: id, text: "open spotify", backend: .mac, folder: nil))
    #expect(try await until(s) { if case .step = $0 { true } else { false } } == .step(id: id, seq: 1, text: "Opening"))
    #expect(try await until(s) { if case .answer = $0 { true } else { false } } == .answer(id: id, seq: 2, text: "Done", status: .done))
    #expect(try await until(s) { if case .screenshot = $0 { true } else { false } } == .screenshot(id: id, seq: 3, jpeg: Data([0xFF, 0xD8, 0xFF])))
    await h.server.stop()
}

@Test(.timeLimit(.minutes(1))) func badAskGetsAReadableError() async throws {
    let h = try await Harness.make()
    let s = try await h.pair(.generate())
    _ = try await next(s)
    try await s.send(ClientMessage.ask(id: UUID(), text: "x", backend: .codex, folder: "/tmp"))
    #expect(try await until(s) { if case .answer = $0 { true } else { false } }.isAnswer("Codex isn't set up on this Mac.", .failed))
    await h.server.stop()
}

@Test(.timeLimit(.minutes(1))) func newConnectionReplacesTheOld() async throws {
    let h = try await Harness.make()
    let phone = IdentityKey.generate()
    let old = try await h.pair(phone)
    _ = try await next(old)
    let fresh = try await h.connect(phone)
    _ = try await next(fresh)
    await #expect(throws: (any Error).self) { try await old.send(ClientMessage.ping); _ = try await next(old) }
    try await fresh.send(ClientMessage.ping)
    #expect(try await next(fresh) == .pong)
    await h.server.stop()
}

@Test(.timeLimit(.minutes(1))) func silentClientIsDropped() async throws {
    let h = try await Harness.make(handshakeTimeout: 0.5)
    let c = try await WebSocketConnection.connect(host: "127.0.0.1", port: h.port)   // never sends a hello
    let start = Date()
    await #expect(throws: (any Error).self) { _ = try await c.receive() }
    #expect(Date().timeIntervalSince(start) < 5)
    await h.server.stop()
}

/// Screen service fake: on start sends a format and one keyframe; records acks.
actor FakeScreen: ScreenService {
    var started: [(UInt32?, Int)] = []
    var stops = 0
    var acks: [UInt32] = []
    var viewing = false
    let display = DisplayInfo(id: 2, name: "External", frame: CGRect(x: -1920, y: -603, width: 1920, height: 1080), scale: 1, isMain: false)
    func displays() async -> [DisplayInfo] { [display] }
    func start(displayId: UInt32?, maxWidth: Int, send: @escaping @Sendable (Frame) async -> Void,
               format: @escaping @Sendable (ServerMessage) async -> Void) async throws {
        started.append((displayId, maxWidth)); viewing = true
        await format(.videoFormat(width: 1600, height: 900, parameterSets: [Data([0x67]), Data([0x68])]))
        await send(.video(VideoFrame(seq: 1, isKeyframe: true, ptsMicros: 0, data: Data([0, 0, 0, 1, 0x65]))))
    }
    func stop() async { stops += 1; viewing = false }
    func ack(_ seq: UInt32) async { acks.append(seq) }
    var isViewing: Bool { viewing }
    var viewedDisplay: DisplayInfo? { viewing ? display : nil }
}

@Test(.timeLimit(.minutes(1))) func screenStreamsToThePhone() async throws {
    let screen = FakeScreen()
    let h = try await Harness.make(screen: screen)
    let s = try await h.pair(.generate())
    _ = try await next(s)
    try await s.send(ClientMessage.screenStart(displayId: 2, maxWidth: 9999))
    var gotFormat = false, gotFrame = false, sawViewing = false
    while !(gotFormat && gotFrame && sawViewing) {
        switch try await s.receive() {
        case .video(let f): #expect(f.isKeyframe); gotFrame = true
        case .json(let d):
            let m = try WireCodec.decode(ServerMessage.self, from: d)
            if case .videoFormat = m { gotFormat = true }
            if case .status(let st) = m, st.viewing { sawViewing = true }
        }
    }
    #expect(await screen.started.first?.1 == 2560)              // capped
    try await s.send(ClientMessage.videoAck(seq: 1))
    try await s.send(ClientMessage.screenStop)
    _ = try await until(s) { if case .status(let st) = $0 { !st.viewing } else { false } }
    #expect(await screen.acks == [1])
    #expect(await screen.stops >= 1)
    await h.server.stop()
}

@Test(.timeLimit(.minutes(1))) func disconnectStopsTheStream() async throws {
    let screen = FakeScreen()
    let h = try await Harness.make(screen: screen)
    let s = try await h.pair(.generate())
    _ = try await next(s)
    try await s.send(ClientMessage.screenStart(displayId: nil, maxWidth: 1200))
    _ = try await until(s) { if case .videoFormat = $0 { true } else { false } }
    s.close()
    var stopped = false
    for _ in 0..<250 { if await screen.stops > 0 { stopped = true; break }; try await Task.sleep(for: .milliseconds(20)) }
    #expect(stopped)
    await h.server.stop()
}

/// Screen fake whose start takes a while, like ScreenCaptureKit asking for content.
actor SlowScreen: ScreenService {
    var viewing = false
    var stops = 0
    func displays() async -> [DisplayInfo] { [] }
    func start(displayId: UInt32?, maxWidth: Int, send: @escaping @Sendable (Frame) async -> Void,
               format: @escaping @Sendable (ServerMessage) async -> Void) async throws {
        try await Task.sleep(for: .milliseconds(400))
        viewing = true
    }
    func stop() async { stops += 1; viewing = false }
    func ack(_ seq: UInt32) async {}
    var isViewing: Bool { viewing }
    var viewedDisplay: DisplayInfo? { nil }
}

@Test(.timeLimit(.minutes(1))) func phoneLeavingDuringScreenStartLeavesNothingRunning() async throws {
    let screen = SlowScreen()
    let h = try await Harness.make(screen: screen)
    let s = try await h.pair(.generate())
    _ = try await next(s)
    try await s.send(ClientMessage.screenStart(displayId: nil, maxWidth: 1200))
    try await Task.sleep(for: .milliseconds(100))
    s.close()                                         // phone leaves while the screen is still starting
    try await Task.sleep(for: .milliseconds(800))
    #expect(await screen.viewing == false)
    await h.server.stop()
}

@Test(.timeLimit(.minutes(1))) func macStopDuringScreenStartWins() async throws {
    let screen = SlowScreen()
    let h = try await Harness.make(screen: screen)
    let s = try await h.pair(.generate())
    _ = try await next(s)
    try await s.send(ClientMessage.screenStart(displayId: nil, maxWidth: 1200))
    try await Task.sleep(for: .milliseconds(100))
    await h.server.stopScreen()                       // the Mac user presses Stop while it's starting
    try await Task.sleep(for: .milliseconds(800))
    #expect(await screen.viewing == false)
    await h.server.stop()
}

actor RecordingInjector: InputInjecting {
    var events: [(InputEvent, UInt32)] = []
    var releases = 0
    func inject(_ e: InputEvent, display: DisplayInfo) async { events.append((e, display.id)) }
    func releaseAll() async { releases += 1 }
}

@Test(.timeLimit(.minutes(1))) func inputIgnoredUnlessControlling() async throws {
    let screen = FakeScreen(), injector = RecordingInjector()
    let h = try await Harness.make(screen: screen, injector: injector)
    let s = try await h.pair(.generate())
    _ = try await next(s)
    try await s.send(ClientMessage.control(enabled: true))            // not viewing yet: refused
    try await s.send(ClientMessage.input(.click(.left, count: 1)))
    try await s.send(ClientMessage.screenStart(displayId: 2, maxWidth: 1600))
    _ = try await until(s) { if case .status(let st) = $0 { st.viewing } else { false } }
    try await s.send(ClientMessage.input(.click(.left, count: 1)))   // viewing but control off: dropped
    try await s.send(ClientMessage.control(enabled: true))
    let on = try await until(s) { if case .status(let st) = $0 { st.controlling } else { false } }
    #expect({ if case .status(let st) = on { st.viewing } else { false } }())
    try await s.send(ClientMessage.input(.moveTo(x: 0.5, y: 0.5)))
    try await s.send(ClientMessage.ping)
    _ = try await until(s) { $0 == .pong }
    let recorded = await injector.events
    #expect(recorded.count == 1)
    #expect(recorded.first?.0 == .moveTo(x: 0.5, y: 0.5) && recorded.first?.1 == 2)
    try await s.send(ClientMessage.screenStop)
    _ = try await until(s) { if case .status(let st) = $0 { !st.controlling && !st.viewing } else { false } }
    try await s.send(ClientMessage.input(.click(.left, count: 1)))
    try await s.send(ClientMessage.ping)
    _ = try await until(s) { $0 == .pong }
    #expect(await injector.events.count == 1)
    await h.server.stop()
}

@Test(.timeLimit(.minutes(1))) func reopeningTheScreenStartsWithControlOff() async throws {
    let screen = FakeScreen(), injector = RecordingInjector()
    let h = try await Harness.make(screen: screen, injector: injector)
    let s = try await h.pair(.generate())
    _ = try await next(s)
    try await s.send(ClientMessage.screenStart(displayId: 2, maxWidth: 1600))
    _ = try await until(s) { if case .status(let st) = $0 { st.viewing } else { false } }
    try await s.send(ClientMessage.control(enabled: true))
    _ = try await until(s) { if case .status(let st) = $0 { st.controlling } else { false } }
    try await s.send(ClientMessage.screenStart(displayId: 2, maxWidth: 1600))
    let st = try await until(s) { if case .status(let st) = $0 { st.viewing } else { false } }
    #expect({ if case .status(let x) = st { !x.controlling } else { false } }())
    await h.server.stop()
}

@Test(.timeLimit(.minutes(1))) func silentPhoneIsDroppedAndItsStreamStopped() async throws {
    let screen = FakeScreen()
    let h = try await Harness.make(screen: screen, idleTimeout: 0.6)
    let s = try await h.pair(.generate())
    _ = try await next(s)
    try await s.send(ClientMessage.screenStart(displayId: nil, maxWidth: 1200))
    _ = try await until(s) { if case .videoFormat = $0 { true } else { false } }
    // The phone goes quiet (no pings, no acks) without closing the connection.
    var stopped = false
    for _ in 0..<150 { if await screen.stops > 0 { stopped = true; break }; try await Task.sleep(for: .milliseconds(20)) }
    #expect(stopped)
    await #expect(throws: (any Error).self) { while true { _ = try await next(s) } }
    await h.server.stop()
}

@Test(.timeLimit(.minutes(1))) func snapshotShowsWhoIsConnectedAndWhatTheyAreDoing() async throws {
    let screen = FakeScreen()
    let h = try await Harness.make(screen: screen, injector: RecordingInjector())
    #expect(await h.server.snapshot() == HelperSnapshot(phoneName: nil, viewing: false, controlling: false, busy: false))
    let s = try await h.pair(.generate())
    _ = try await next(s)
    try await s.send(ClientMessage.screenStart(displayId: nil, maxWidth: 1200))
    _ = try await until(s) { if case .status(let st) = $0 { st.viewing } else { false } }
    try await s.send(ClientMessage.control(enabled: true))
    _ = try await until(s) { if case .status(let st) = $0 { st.controlling } else { false } }
    #expect(await h.server.snapshot() == HelperSnapshot(phoneName: "Phone", viewing: true, controlling: true, busy: false))
    await h.server.stopScreen()
    #expect(await h.server.snapshot() == HelperSnapshot(phoneName: "Phone", viewing: false, controlling: false, busy: false))
    await h.server.stop()
}

@Test(.timeLimit(.minutes(1))) func revocationHoldsEvenIfTheStoreStillHasThePhone() async throws {
    let h = try await Harness.make()
    let phone = IdentityKey.generate()
    let s = try await h.pair(phone)
    _ = try await next(s)
    await h.server.disconnect(publicKey: phone.publicKeyData)     // e.g. the store write failed
    #expect(h.devices.contains(publicKey: phone.publicKeyData))
    await #expect(throws: (any Error).self) { let again = try await h.connect(phone); try await again.send(ClientMessage.ping); _ = try await next(again) }
    await h.server.stop()
}

@Test(.timeLimit(.minutes(1))) func reconnectingStartsWithControlOffAndTheOldStreamStopped() async throws {
    let screen = FakeScreen(), injector = RecordingInjector()
    let h = try await Harness.make(screen: screen, injector: injector)
    let phone = IdentityKey.generate()
    let s = try await h.pair(phone)
    _ = try await next(s)
    try await s.send(ClientMessage.screenStart(displayId: nil, maxWidth: 1200))
    _ = try await until(s) { if case .status(let st) = $0 { st.viewing } else { false } }
    try await s.send(ClientMessage.control(enabled: true))
    _ = try await until(s) { if case .status(let st) = $0 { st.controlling } else { false } }
    let fresh = try await h.connect(phone)                       // e.g. after a Wi-Fi blip
    guard case .status(let st) = try await next(fresh) else { Issue.record("expected status"); return }
    #expect(!st.controlling && !st.viewing)
    #expect(await screen.stops >= 1)
    #expect(await injector.releases >= 1)
    await h.server.stop()
}

@Test(.timeLimit(.minutes(1))) func anotherDeviceTakingOverTellsTheOldOne() async throws {
    let h = try await Harness.make()
    let a = try await h.pair(.generate())
    _ = try await next(a)
    let b = try await h.pair(.generate())
    _ = try await next(b)
    #expect(try await until(a) { $0 == .replaced } == .replaced)
    await h.server.stop()
}

@Test(.timeLimit(.minutes(1))) func slowApprovalStillPairs() async throws {
    let h = try await Harness.make(handshakeTimeout: 0.2, approveDelay: 1.0)
    let payload = await h.pairing.open(macName: "Test Mac", host: "127.0.0.1", port: h.port, macKey: h.macId.publicKeyData)
    let phone = IdentityKey.generate()
    let s = try await h.connect(phone)
    try await s.send(ClientMessage.pairRequest(deviceName: "Phone", code: payload.code))
    #expect(try await next(s) == .pairResult(accepted: true, macName: "Test Mac"))
    await h.server.stop()
}

@Test(.timeLimit(.minutes(1))) func turningControlOffReleasesHeldButtons() async throws {
    let screen = FakeScreen(), injector = RecordingInjector()
    let h = try await Harness.make(screen: screen, injector: injector)
    let s = try await h.pair(.generate())
    _ = try await next(s)
    try await s.send(ClientMessage.screenStart(displayId: nil, maxWidth: 1200))
    _ = try await until(s) { if case .status(let st) = $0 { st.viewing } else { false } }
    try await s.send(ClientMessage.control(enabled: true))
    _ = try await until(s) { if case .status(let st) = $0 { st.controlling } else { false } }
    try await s.send(ClientMessage.input(.button(.left, down: true)))
    try await s.send(ClientMessage.control(enabled: false))
    _ = try await until(s) { if case .status(let st) = $0 { !st.controlling } else { false } }
    #expect(await injector.releases >= 1)
    await h.server.stop()
}

@Test(.timeLimit(.minutes(1))) func theMacEnforcesItsOwnStop() async throws {
    let screen = FakeScreen()
    let h = try await Harness.make(screen: screen)
    let phone = IdentityKey.generate()
    let s = try await h.pair(phone)
    _ = try await next(s)
    try await s.send(ClientMessage.screenStart(displayId: nil, maxWidth: 1200))
    _ = try await until(s) { if case .status(let st) = $0 { st.viewing } else { false } }
    await h.server.stopScreen(byMacUser: true)
    _ = try await until(s) { if case .status(let st) = $0 { !st.viewing && st.screenStoppedByMac } else { false } }
    let again = try await h.connect(phone)                       // reconnect and try to resume automatically
    _ = try await next(again)
    try await again.send(ClientMessage.screenResume(displayId: nil, maxWidth: 1200))
    try await again.send(ClientMessage.ping)
    _ = try await until(again) { $0 == .pong }
    #expect(await screen.started.count == 1)                     // refused
    try await again.send(ClientMessage.screenStart(displayId: nil, maxWidth: 1200))   // the phone user asks again
    let on = try await until(again) { if case .status(let st) = $0 { st.viewing } else { false } }
    #expect({ if case .status(let st) = on { !st.screenStoppedByMac } else { false } }())
    await h.server.stop()
}

private extension ServerMessage {
    func isAnswer(_ text: String, _ status: RequestStatus) -> Bool { if case .answer(_, _, text, status) = self { true } else { false } }
}

@Test(.timeLimit(.minutes(1))) func phoneCanSeeAndForgetMemories() async throws {
    let memory = MemoryStore(url: tempFile("memory"))
    let phone = IdentityKey.generate(), other = IdentityKey.generate()
    let kept = try #require(memory.add("My sister is called Mei", owner: phone.publicKeyData))
    let gone = try #require(memory.add("I like oat milk", owner: phone.publicKeyData))
    let theirs = try #require(memory.add("Their secret", owner: other.publicKeyData))
    let mac = try #require(memory.add("Added on the Mac"))
    let h = try await Harness.make(memory: memory)
    let s = try await h.pair(phone)
    try await s.send(ClientMessage.memories)
    let first = try await until(s) { if case .memories = $0 { true } else { false } }
    #expect(first == .memories([MemoryFact(id: kept.id, text: kept.text, added: kept.added), MemoryFact(id: gone.id, text: gone.text, added: gone.added)]))
    try await s.send(ClientMessage.forget(gone.id))
    let after = try await until(s) { if case .memories = $0 { true } else { false } }
    #expect(after == .memories([MemoryFact(id: kept.id, text: kept.text, added: kept.added)]))
    for id in [theirs.id, mac.id] {
        try await s.send(ClientMessage.forget(id))
        _ = try await until(s) { if case .memories = $0 { true } else { false } }
    }
    #expect(memory.facts.map(\.id) == [kept.id, theirs.id, mac.id])   // another phone's and the Mac's stay
    await h.server.stop()
}

@MainActor @Test func refreshingPairingDuringApprovalPreservesOnlyTheNewCode() async {
    @MainActor final class Fixture {
        var newCode: String?
        var controller: PairingController!
        let key = IdentityKey.generate().publicKeyData
        func open() -> String {
            controller.open(macName: "Test", host: "127.0.0.1", port: 47800, macKey: key).code
        }
    }
    let state = Fixture()
    let devices = PairedDeviceStore(url: tempFile("refreshed-devices"))
    state.controller = PairingController(store: devices) { [unowned state] _ in
        if state.newCode == nil { state.newCode = state.open() }
        return true
    }
    let old = state.open()
    let phone = IdentityKey.generate().publicKeyData
    let stale = await state.controller.handle(deviceName: "Phone", code: old, publicKey: phone)
    #expect(!stale)
    #expect(!devices.contains(publicKey: phone))
    #expect(state.controller.isOpen)
    let fresh = await state.controller.handle(deviceName: "Phone", code: state.newCode ?? "", publicKey: phone)
    #expect(fresh)
    #expect(devices.contains(publicKey: phone))
}
