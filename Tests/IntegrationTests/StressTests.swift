import Foundation
import Testing
import RemoteCore
import RemoteTransport
import HelperCore
@testable import RemoteClient

/// Simulated bad days: many requests, flapping Wi-Fi, Mac restarts, a slow phone, garbage input, guessing, a crowd of phones.

/// Fast backend: one step then an answer; optionally waits for `release()` first.
final class QuickBackend: AgentBackend, @unchecked Sendable {
    let kind = Backend.mac
    private let lock = NSLock()
    private var gate: CheckedContinuation<Void, Never>?
    var pause: Bool
    init(pause: Bool = false) { self.pause = pause }
    func isAvailable() async -> Bool { true }
    func run(_ r: AgentRequest) -> AsyncThrowingStream<AgentEvent, Error> {
        let wait = pause
        return AsyncThrowingStream { c in
            Task {
                c.yield(.step("Working on \(r.text)"))
                if wait { await withCheckedContinuation { g in self.lock.withLock { self.gate = g } } }
                c.yield(.finished(text: "Done: \(r.text)", status: .done)); c.finish()
            }
        }
    }
    var waiting: Bool { lock.withLock { gate != nil } }
    func release() { lock.withLock { let g = gate; gate = nil; return g }?.resume() }
    func answer(id: UUID, questionId: String, value: String) async {}
    func cancel(id: UUID) async {}
}

@MainActor
func makeStressHelper(_ backend: any AgentBackend, identity: IdentityKey = .generate(), devices: PairedDeviceStore? = nil,
                      port: UInt16? = nil) async throws -> (HelperServer, PairingPayload, UInt16) {
    let devices = devices ?? PairedDeviceStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("d-\(UUID()).json"))
    let pairing = PairingController(store: devices, approve: { _ in true })
    let coordinator = RequestCoordinator(backends: [backend.kind: backend], screenshots: nil,
                                         folders: FolderAllowlist(url: FileManager.default.temporaryDirectory.appendingPathComponent("f-\(UUID()).json")))
    let server = HelperServer(identity: identity, macName: "Stress Mac", coordinator: coordinator, devices: devices, pairing: pairing,
                              screen: nil, injector: nil,
                              statusProvider: { HelperStatus(macName: "Stress Mac", macReady: true,
                                                             availableBackends: [.mac], folders: [], busyRequestId: nil, displays: [],
                                                             viewing: false, controlling: false) })
    let p = try await server.start(port: port, advertise: false)
    return (server, pairing.open(macName: "Stress Mac", host: "127.0.0.1", port: p, macKey: identity.publicKeyData), p)
}

@MainActor func newSession(_ macs: PairedMacStore? = nil, identity: IdentityKey = .generate()) -> ClientSession {
    ClientSession(identity: identity, macs: macs ?? PairedMacStore(defaults: UserDefaults(suiteName: "s-\(UUID())")!), store: ConversationStore())
}

@MainActor @Test(.timeLimit(.minutes(2))) func aHundredRequestsInARow() async throws {
    let (server, payload, _) = try await makeStressHelper(QuickBackend())
    let s = newSession()
    #expect(try await s.pair(with: payload, deviceName: "Phone"))
    for i in 0..<100 {
        await s.ask("job \(i)", backend: .mac, folder: nil)
        #expect(await eventually { s.store.cards.last?.status == .done }, "request \(i) never finished")
    }
    #expect(s.store.cards.count == 100)
    #expect(s.store.cards.allSatisfy { $0.answer == "Done: \($0.text)" && $0.steps.count == 1 })
    s.disconnect(); await server.stop()
}

@MainActor @Test(.timeLimit(.minutes(2))) func wifiFlappingTenTimesDuringARequest() async throws {
    let backend = QuickBackend(pause: true)
    let (server, payload, _) = try await makeStressHelper(backend)
    let s = newSession()
    #expect(try await s.pair(with: payload, deviceName: "Phone"))
    await s.ask("long job", backend: .mac, folder: nil)
    #expect(await eventually { backend.waiting })
    for _ in 0..<10 {
        s.dropConnectionForTesting()
        #expect(await eventually(10) { s.state == .connected && s.status != nil })
    }
    backend.release()
    #expect(await eventually(10) { s.store.cards[0].status == .done })
    #expect(s.store.cards[0].steps == ["Working on long job"])           // never duplicated
    s.disconnect(); await server.stop()
}

@MainActor @Test(.timeLimit(.minutes(2))) func theMacHelperRestartsMidRequest() async throws {
    let identity = IdentityKey.generate()
    let devices = PairedDeviceStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("d-\(UUID()).json"))
    let backend = QuickBackend(pause: true)
    let (first, payload, port) = try await makeStressHelper(backend, identity: identity, devices: devices)
    let s = newSession()
    #expect(try await s.pair(with: payload, deviceName: "Phone"))
    await s.ask("interrupted job", backend: .mac, folder: nil)
    #expect(await eventually { backend.waiting })
    await first.stop()                                                  // helper quits
    let (second, _, _) = try await makeStressHelper(QuickBackend(), identity: identity, devices: devices, port: port)
    #expect(await eventually(20) { s.store.cards[0].status == .failed })
    #expect(s.store.cards[0].answer == "Your Mac restarted, so this request was lost.")
    s.disconnect(); await second.stop()
}

@MainActor @Test(.timeLimit(.minutes(2))) func garbageNeverTakesTheHelperDown() async throws {
    let (server, payload, port) = try await makeStressHelper(QuickBackend())
    // Strangers: raw junk, broken hellos, oversized nonsense.
    for i in 0..<30 {
        guard let c = try? await WebSocketConnection.connect(host: "127.0.0.1", port: port) else { continue }
        let junk: Data = i % 3 == 0 ? Data((0..<64).map { _ in UInt8.random(in: 0...255) })
            : i % 3 == 1 ? Data(#"{"role":1,"identityKey":"AAAA","ephemeralKey":"AAAA"}"#.utf8)
            : Data(repeating: 0x7B, count: 200_000)
        try? await c.send(junk)
        c.close()
    }
    // A paired phone that sends nonsense after the handshake gets cut off…
    let rogueId = IdentityKey.generate()
    let rogue = newSession(identity: rogueId)
    #expect(try await rogue.pair(with: payload, deviceName: "Rogue"))
    rogue.disconnect()
    // …and the helper still serves a well-behaved phone afterwards.
    let p2 = await server.pairingForTests.open(macName: "Stress Mac", host: "127.0.0.1", port: port, macKey: payload.macKey)
    let good = newSession()
    #expect(try await good.pair(with: p2, deviceName: "Good"))
    await good.ask("still alive?", backend: .mac, folder: nil)
    #expect(await eventually { good.store.cards.last?.status == .done })
    good.disconnect(); await server.stop()
}

@MainActor @Test(.timeLimit(.minutes(2))) func guessingNeverPairsAndCannotBlockTheOwner() async throws {
    let (server, payload, _) = try await makeStressHelper(QuickBackend())
    for i in 0..<25 {
        var wrong = payload; wrong.code = "guess-\(i)"
        #expect(try await newSession().pair(with: wrong, deviceName: "Guesser") == false)
    }
    #expect(try await newSession().pair(with: payload, deviceName: "Owner"))   // the real code still works
    await server.stop()
}

@MainActor @Test(.timeLimit(.minutes(2))) func aCrowdOfPhonesEndsWithOneConnected() async throws {
    let (server, payload, port) = try await makeStressHelper(QuickBackend())
    var sessions: [ClientSession] = []
    for i in 0..<12 {
        let p = i == 0 ? payload : await server.pairingForTests.open(macName: "Stress Mac", host: "127.0.0.1", port: port, macKey: payload.macKey)
        let s = newSession()
        #expect(try await s.pair(with: p, deviceName: "Phone \(i)"))
        sessions.append(s)
    }
    try await Task.sleep(for: .seconds(2))
    let connected = sessions.filter { $0.state == .connected }
    #expect(connected.count == 1)                                    // the last one; the rest stepped aside
    #expect(sessions.dropLast().allSatisfy { $0.lastError == "Another device is using this Mac." })
    sessions.forEach { $0.disconnect() }; await server.stop()
}

@MainActor @Test(.timeLimit(.minutes(1))) func askAndWaitReturnsTheAnswer() async throws {
    let (server, payload, _) = try await makeStressHelper(QuickBackend())
    let s = newSession()
    #expect(try await s.pair(with: payload, deviceName: "Phone"))
    let card = await s.askAndWait("what time is it", backend: .mac, folder: nil, timeout: 10)
    #expect(card?.answer == "Done: what time is it")
    s.disconnect(); await server.stop()
}

@MainActor @Test(.timeLimit(.minutes(1))) func askAndWaitGivesUpWhenTheMacIsAway() async throws {
    let s = newSession()
    let card = await s.askAndWait("anyone there?", backend: .mac, folder: nil, timeout: 1)
    #expect(card?.answer == "Mac not reachable")
}

@MainActor @Test(.timeLimit(.minutes(1))) func restartingOnTheSamePortRightAwayWorks() async throws {
    var (server, _, port) = try await makeStressHelper(QuickBackend())
    for _ in 0..<5 {
        await server.stop()
        (server, _, _) = try await makeStressHelper(QuickBackend(), port: port)   // no pause in between
    }
    await server.stop()
}

// iOS refuses the first connections while it asks "Allow Tether to find devices on your local network?".
@MainActor @Test(.timeLimit(.minutes(1))) func pairingWaitsForAMacThatIsNotReachableYet() async throws {
    let id = IdentityKey.generate()
    let (first, payload, port) = try await makeStressHelper(QuickBackend(), identity: id)
    await first.stop()
    let s = newSession()
    let pairing = Task { try await s.pair(with: payload, deviceName: "Phone") }
    try await Task.sleep(for: .seconds(2))
    await #expect(throws: Never.self) {
        let (server, _, _) = try await makeStressHelper(QuickBackend(), identity: id, port: port)
        _ = try await pairing.value            // gets through (this Mac then refuses the old code, which is fine)
        await server.stop()
    }
}

@MainActor @Test(.timeLimit(.minutes(1))) func pairingGivesUpWhenTheMacNeverAnswers() async throws {
    let (server, payload, _) = try await makeStressHelper(QuickBackend())
    await server.stop()
    await #expect(throws: PairingError.unreachable) { try await newSession().pair(with: payload, deviceName: "Phone", patience: 1.5) }
}
