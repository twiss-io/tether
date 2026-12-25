import Foundation
import Testing
import RemoteCore
import HelperCore
import RemoteTransport
@testable import RemoteClient

/// The real relay (relay/src/index.ts) running locally under wrangler, shared by these tests.
/// Skipped when the relay's packages aren't installed (`cd relay && npm install`).
enum LocalRelay {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("relay")
    static let wrangler = folder.appendingPathComponent("node_modules/.bin/wrangler")

    static let node: String? = {
        var dirs = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        dirs += ["/opt/homebrew/bin", "/usr/local/bin"]
        let nvm = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".nvm/versions/node")
        if let vs = try? FileManager.default.contentsOfDirectory(atPath: nvm.path) {
            dirs += vs.sorted().reversed().map { nvm.appendingPathComponent($0).appendingPathComponent("bin").path }
        }
        return dirs.first { FileManager.default.isExecutableFile(atPath: $0 + "/node") }
    }()

    /// TETHER_TEST_RELAY (and its password) run these tests against a relay that's already up, such as a deployed one.
    static let token = ProcessInfo.processInfo.environment["TETHER_TEST_RELAY_TOKEN"]
    static var available: Bool { ProcessInfo.processInfo.environment["TETHER_TEST_RELAY"] != nil || node != nil && FileManager.default.fileExists(atPath: wrangler.path) }

    /// Starts once; later callers get the same address.
    static func url() async throws -> URL { try await Launcher.shared.url() }

    actor Launcher {
        static let shared = Launcher()
        private var started: URL?
        func url() async throws -> URL {
            if let started { return started }
            if let given = ProcessInfo.processInfo.environment["TETHER_TEST_RELAY"], let u = URL(string: given) { started = u; return u }
            let port = Int.random(in: 20_000..<40_000)
            let p = Process()
            p.executableURL = wrangler
            p.currentDirectoryURL = folder
            p.arguments = ["dev", "--ip", "127.0.0.1", "--port", String(port), "--persist-to",
                           FileManager.default.temporaryDirectory.appendingPathComponent("relay-\(UUID())").path,
                           "--show-interactive-dev-session=false"]
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = node! + ":" + (env["PATH"] ?? "/usr/bin:/bin")
            env["WRANGLER_SEND_METRICS"] = "false"
            p.environment = env
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            LocalRelay.process = p
            atexit { LocalRelay.process?.terminate() }   // don't leave the relay running after the tests
            var health = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/health")!)
            health.timeoutInterval = 1
            for _ in 0..<150 {
                if let (_, r) = try? await URLSession.shared.data(for: health), (r as? HTTPURLResponse)?.statusCode == 200 {
                    started = URL(string: "ws://127.0.0.1:\(port)")!
                    return started!
                }
                try await Task.sleep(for: .milliseconds(200))
            }
            p.terminate()
            throw TransportError.failed("relay didn't start")
        }
    }
    nonisolated(unsafe) static var process: Process?
}

@Suite(.serialized, .enabled(if: LocalRelay.available, "relay packages not installed"))
struct RelayEndToEnd {

    @MainActor @Test(.timeLimit(.minutes(1))) func aMacHostsAndAPhoneReachesItThroughTheRelay() async throws {
        let relay = try await LocalRelay.url()
        let mac = IdentityKey.generate()
        let host = RelayHost(relay: relay, token: LocalRelay.token, identity: mac)
        host.start()
        defer { host.stop() }
        #expect(await eventually(10) { host.state == .online })

        async let accepted: SecureSession = {
            for await c in host.connections { return try await SecureSession.accept(c, identity: mac) }
            throw TransportError.closed
        }()
        let phone = try await RelayDial.connect(relay: relay, macKey: mac.publicKeyData)
        let s = try await SecureSession.open(phone, identity: .generate(), expectedServerKey: mac.publicKeyData)
        let m = try await accepted
        try await s.send(.json(Data("hello".utf8)))
        #expect(try await m.receive() == .json(Data("hello".utf8)))
        try await m.send(.json(Data("hi".utf8)))
        #expect(try await s.receive() == .json(Data("hi".utf8)))
        s.close(); m.close()
    }

    @Test(.timeLimit(.minutes(1))) func aPhoneCantReachAMacThatIsntHosting() async throws {
        let relay = try await LocalRelay.url()
        await #expect(throws: (any Error).self) {
            _ = try await RelayDial.connect(relay: relay, macKey: IdentityKey.generate().publicKeyData)
        }
    }

    @MainActor @Test(.timeLimit(.minutes(1))) func askAwayFromHome() async throws {
        let relay = try await LocalRelay.url()
        let backend = E2EBackend()
        let (server, payload, host) = try await makeRelayHelper(backend, relay: relay)
        defer { host.stop() }
        #expect(await eventually(10) { host.state == .online })
        let store = ConversationStore()
        // Port 1: nothing answers at the Mac's home address, so only the relay can work.
        let session = try await leaveHome(payload, findingAtHomeAddress: 1, store: store)
        #expect(await eventually(10) { session.state == .connected })
        await session.ask("hello", backend: .mac, folder: nil)
        #expect(await eventually(10) { store.cards.first?.answer == "All done" })

        // The connection drops: the phone finds its way back through the relay.
        session.dropConnectionForTesting()
        #expect(await eventually { session.state != .connected })
        #expect(await eventually(15) { session.state == .connected })
        await session.ask("again", backend: .mac, folder: nil)
        #expect(await eventually(10) { store.cards.count == 2 && store.cards.last?.answer == "All done" })
        await server.stop()
    }

    @MainActor @Test(.timeLimit(.minutes(1))) func aPhonePairedAtHomeLearnsTheRelay() async throws {
        let relay = try await LocalRelay.url()
        let (server, payload, host) = try await makeRelayHelper(E2EBackend(), relay: relay)
        defer { host.stop() }
        let macs = PairedMacStore(defaults: UserDefaults(suiteName: "relay-\(UUID())")!)
        let session = ClientSession(identity: .generate(), macs: macs, store: ConversationStore())
        #expect(try await session.pair(with: payload, deviceName: "Home Phone"))
        #expect(await eventually { macs.macs.first?.relay == relay.absoluteString })
        #expect(session.mac?.relay == relay.absoluteString)
        await server.stop()
    }

    /// Even with a valid code, and even from something that isn't our app.
    @MainActor @Test(.timeLimit(.minutes(1))) func theMacRefusesPairingThroughTheRelay() async throws {
        let relay = try await LocalRelay.url()
        let (server, payload, host) = try await makeRelayHelper(E2EBackend(), relay: relay)
        defer { host.stop() }
        #expect(await eventually(10) { host.state == .online })
        let c = try await RelayDial.connect(relay: relay, macKey: payload.macKey)
        let s = try await SecureSession.open(c, identity: .generate(), expectedServerKey: payload.macKey)
        try? await s.send(ClientMessage.pairRequest(deviceName: "Stranger", code: payload.code))
        await #expect(throws: (any Error).self) { _ = try await s.receive() }
        // The code wasn't used up: the real phone can still pair at home.
        let home = ClientSession(identity: .generate(), macs: PairedMacStore(defaults: UserDefaults(suiteName: "relay-\(UUID())")!), store: ConversationStore())
        #expect(try await home.pair(with: payload, deviceName: "Phone"))
        home.disconnect()
        await server.stop()
    }

    @MainActor @Test(.timeLimit(.minutes(1))) func turningTheRelayOffCutsOffAPhoneUsingIt() async throws {
        let relay = try await LocalRelay.url()
        let (server, payload, host) = try await makeRelayHelper(E2EBackend(), relay: relay)
        #expect(await eventually(10) { host.state == .online })
        let session = try await leaveHome(payload, findingAtHomeAddress: 1, store: ConversationStore())
        #expect(await eventually(10) { session.state == .connected })
        host.stop()
        #expect(await eventually(3) { session.state != .connected })
        try? await Task.sleep(for: .seconds(2))
        #expect(session.state != .connected)
        #expect(await server.snapshot().phoneName == nil)
        session.disconnect()
        await server.stop()
    }

    /// The live screen and control, at realistic sizes: a big first picture, then a steady stream, while the phone steers.
    @MainActor @Test(.timeLimit(.minutes(1))) func theScreenAndControlWorkThroughTheRelay() async throws {
        let relay = try await LocalRelay.url()
        let screen = StreamingScreen(), hands = RecordingHands()
        let (server, payload, host) = try await makeRelayHelper(E2EBackend(), relay: relay, screen: screen, injector: hands)
        defer { host.stop() }
        #expect(await eventually(10) { host.state == .online })
        let me = IdentityKey.generate()
        let home = ClientSession(identity: me, macs: PairedMacStore(defaults: UserDefaults(suiteName: "relay-\(UUID())")!), store: ConversationStore())
        #expect(try await home.pair(with: payload, deviceName: "Phone"))
        home.disconnect()

        let s = try await SecureSession.open(try await RelayDial.connect(relay: relay, macKey: payload.macKey), identity: me, expectedServerKey: payload.macKey)
        var trips: [Double] = []
        for _ in 0..<10 {
            let t = Date()
            try await s.send(ClientMessage.ping)
            while true { if case .json(let d) = try await s.receive(), case .pong = try WireCodec.decode(ServerMessage.self, from: d) { break } }
            trips.append(Date().timeIntervalSince(t) * 1000)
        }
        let began = Date()
        try await s.send(ClientMessage.screenStart(displayId: nil, maxWidth: 1600))
        var seen: [UInt32] = [], bytes = 0
        while seen.count < StreamingScreen.frames {
            if case .video(let v) = try await s.receive() { seen.append(v.seq); bytes += v.data.count; try await s.send(ClientMessage.videoAck(seq: v.seq)) }
        }
        let took = Date().timeIntervalSince(began)
        #expect(seen == Array(0..<UInt32(StreamingScreen.frames)))       // all of them, in order

        try await s.send(ClientMessage.control(enabled: true))
        let moves = (0..<200).map { InputEvent.moveTo(x: Double($0) / 200, y: 0.5) } + [.click(.left, count: 1), .text("hello")]
        for m in moves { try await s.send(ClientMessage.input(m)) }
        for _ in 0..<500 { if await hands.events.count >= moves.count { break }; try await Task.sleep(for: .milliseconds(20)) }
        #expect(await hands.events == moves)
        print("RELAY round trip \(Int(trips.sorted()[5])) ms (worst \(Int(trips.max()!))), \(bytes / 1024) KB of screen in \(String(format: "%.2f", took)) s")
        s.close()
        await server.stop()
    }

    /// On another network, the Mac's home address can belong to something else entirely.
    @MainActor @Test(.timeLimit(.minutes(1))) func aSilentStrangerAtTheHomeAddressDoesntBlockTheRelay() async throws {
        let silent = try WebSocketServer(port: nil, bonjourName: nil)      // accepts, never answers
        defer { silent.stop() }
        try await reachesTheMac(pastPort: try await silent.port)
    }

    @MainActor @Test(.timeLimit(.minutes(1))) func anotherMacAtTheHomeAddressDoesntBlockTheRelay() async throws {
        let (other, elsewhere) = try await makeHelper(E2EBackend(), name: "Someone Else's Mac")
        try await reachesTheMac(pastPort: elsewhere.port)
        await other.stop()
    }

    @MainActor private func reachesTheMac(pastPort port: UInt16) async throws {
        let relay = try await LocalRelay.url()
        let (server, payload, host) = try await makeRelayHelper(E2EBackend(), relay: relay)
        defer { host.stop() }
        #expect(await eventually(10) { host.state == .online })
        let session = try await leaveHome(payload, findingAtHomeAddress: port, store: ConversationStore())
        #expect(await eventually(10) { session.status?.macName == "Relay Mac" })
        session.disconnect()
        await server.stop()
    }
}

/// Pairs at home, then is somewhere else: the same phone, with something different at the Mac's home address.
@MainActor
func leaveHome(_ payload: PairingPayload, findingAtHomeAddress port: UInt16, store: ConversationStore) async throws -> ClientSession {
    let me = IdentityKey.generate()
    let macs = PairedMacStore(defaults: UserDefaults(suiteName: "relay-\(UUID())")!)
    let home = ClientSession(identity: me, macs: macs, store: ConversationStore())
    #expect(try await home.pair(with: payload, deviceName: "Phone"))
    #expect(await eventually { macs.macs.first?.relay != nil })
    home.disconnect()
    var mac = try #require(macs.macs.first)
    mac.port = port
    let away = ClientSession(identity: me, macs: macs, store: store)
    away.connect(to: mac)
    return away
}

/// A helper reachable on 127.0.0.1 and through the relay, whose status names the relay.
@MainActor
func makeRelayHelper(_ backend: E2EBackend, relay: URL, screen: (any ScreenService)? = nil, injector: (any InputInjecting)? = nil) async throws -> (HelperServer, PairingPayload, RelayHost) {
    let id = IdentityKey.generate()
    let devices = PairedDeviceStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("d-\(UUID()).json"))
    let pairing = PairingController(store: devices, approve: { _ in true })
    let coordinator = RequestCoordinator(backends: [.mac: backend], screenshots: Shot(),
                                         folders: FolderAllowlist(url: FileManager.default.temporaryDirectory.appendingPathComponent("f-\(UUID()).json")))
    let name = "Relay Mac"
    let server = HelperServer(identity: id, macName: name, coordinator: coordinator, devices: devices, pairing: pairing,
                              screen: screen, injector: injector,
                              statusProvider: { HelperStatus(macName: name, macReady: true, availableBackends: [.mac], folders: [],
                                                             busyRequestId: nil, displays: [], viewing: false, controlling: false,
                                                             relay: relay.absoluteString) })
    let port = try await server.start(port: nil, advertise: false)
    let host = RelayHost(relay: relay, token: LocalRelay.token, identity: id)
    await server.serve(host.connections)
    host.start()
    return (server, pairing.open(macName: name, host: "127.0.0.1", port: port, macKey: id.publicKeyData), host)
}

/// Sends a 2 MB first picture, then 60 of 40 KB, like a busy screen.
actor StreamingScreen: ScreenService {
    static let frames = 61
    private(set) var isViewing = false
    var viewedDisplay: DisplayInfo? { DisplayInfo(id: 1, name: "Main", frame: CGRect(x: 0, y: 0, width: 1600, height: 1000), scale: 2, isMain: true) }
    func displays() async -> [DisplayInfo] { [] }
    func start(displayId: UInt32?, maxWidth: Int, send: @escaping @Sendable (Frame) async -> Void,
               format: @escaping @Sendable (ServerMessage) async -> Void) async throws {
        isViewing = true
        Task {
            for i in 0..<Self.frames {
                await send(.video(VideoFrame(seq: UInt32(i), isKeyframe: i == 0, ptsMicros: UInt64(i), data: Data(repeating: UInt8(i), count: i == 0 ? 2 << 20 : 40_000))))
            }
        }
    }
    func stop() async { isViewing = false }
    func ack(_ seq: UInt32) async {}
}

actor RecordingHands: InputInjecting {
    private(set) var events: [InputEvent] = []
    func inject(_ e: InputEvent, display: DisplayInfo) async { events.append(e) }
    func releaseAll() async {}
}
