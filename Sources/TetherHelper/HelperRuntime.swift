import AppKit
import RemoteCore
import HelperCore
import RemoteTransport

/// Everything the helper runs: identity, stores, agents, screen, and the server phones connect to.
@MainActor
final class HelperRuntime {
    static let port: UInt16 = 47800

    let identity: IdentityKey
    let devices = PairedDeviceStore(url: HelperPaths.pairedDevices)
    let folders = FolderAllowlist(url: HelperPaths.folders)
    let hookServer = HookServer(socketURL: HelperPaths.hookSocket)
    let macHookServer = HookServer(socketURL: HelperPaths.macSocket)
    let brains: BrainStore
    let memory: MemoryStore
    let routines: RoutineStore
    private(set) var model: MacModel!
    lazy var automations = AutomationController(model: model!)
    private(set) var privateMode = UserDefaults.standard.bool(forKey: "privateMode")
    private(set) var changingPrivacy = false

    func setPrivate(_ enabled: Bool) async {
        guard !changingPrivacy, let server else { return }
        changingPrivacy = true
        defer { changingPrivacy = false; onChange?() }
        privateMode = enabled
        UserDefaults.standard.set(enabled, forKey: "privateMode")
        updates.checker.setPaused(enabled)
        voice.suspended = enabled
        updatePower()
        if enabled {
            talk.stop()
            (backends[.mac] as? MacBackend)?.clearUndo()
            automations.stop()
            relayHost?.stop(); relayHost = nil
            away.state = .off
        }
        await server.setPrivate(enabled)
        if enabled {
            await (backends[.mac] as? MacBackend)?.stopWaiting()
        } else {
            automations.start()
            await useRelay()
        }
    }

    let updates = MacUpdates()
    let voice = MacVoice()
    private(set) var talk: MacTalk!
    private let power = PowerPolicy()
    func updatePower() {
        if privateMode { power.release() } else { power.refresh() }
    }
    private var inputMonitor: Any?
    private var escWatch: Any?, escLocal: Any?
    private var esc = DoublePress()
    private var clock: Timer?
    let chrome = ChromeBridge()
    let usage = UsageLog(url: HelperPaths.usage)
    let screen = ScreenStreamer()
    let coordinator: RequestCoordinator
    let backends: [Backend: any AgentBackend]
    private(set) var pairing: PairingController!
    private(set) var server: HelperServer!
    var onChange: (() -> Void)?
    let relays: RelayStore
    let away = AwayStatus()
    private var relayHost: RelayHost?
    private var relayRun = 0

    /// "Ask Before Acting" in the Mac's menu. New installs start on. Only the Mac can change it.
    nonisolated static var askFirst: Bool {
        get { UserDefaults.standard.bool(forKey: "askFirst") }
        set { UserDefaults.standard.set(newValue, forKey: "askFirst") }
    }

    /// "Ask Before Risky Actions" in the Mac's menu: on unless turned off here. A phone can't change it.
    nonisolated static var allowRisky: Bool {
        get { UserDefaults.standard.bool(forKey: "allowRisky") }
        set { UserDefaults.standard.set(newValue, forKey: "allowRisky") }
    }

    let macName = Host.current().localizedName ?? "Mac"

    // Keep the lock for the process lifetime. Hook servers remove stale sockets when
    // they start, so a second copy must be stopped before it can disturb a live one.
    private let instanceLock: FileHandle?

    static func live() throws -> HelperRuntime {
        let folder = HelperPaths.support
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fd = open(folder.appendingPathComponent("instance.lock").path,
                      O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let lock = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        // Older installs implicitly defaulted to off. Preserve that behavior if
        // there is existing Tether data, and always honor an explicit preference.
        if UserDefaults.standard.object(forKey: "askFirst") == nil {
            let entries = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            if entries.allSatisfy({ $0 == "instance.lock" || $0 == ".DS_Store" }) {
                askFirst = true
            }
        }
        // Never offer to pair a phone with a temporary key that disappears on quit.
        let identity = try KeychainIdentityStore(service: "io.tethermac.helper", account: "identity").loadOrCreate()
        return HelperRuntime(identity: identity, instanceLock: lock)
    }

    #if DEBUG
    static func sample() -> HelperRuntime {
        HelperRuntime(identity: .generate(), instanceLock: nil)
    }
    #endif

    private init(identity: IdentityKey, instanceLock: FileHandle?) {
        self.identity = identity
        self.instanceLock = instanceLock
        let sample = instanceLock == nil
        let dir = sample ? FileManager.default.temporaryDirectory.appendingPathComponent("tether-sample-\(UUID())") : HelperPaths.support
        memory = MemoryStore(url: dir.appendingPathComponent("memory.json"))
        routines = RoutineStore(url: dir.appendingPathComponent("routines.json"))
        brains = sample ? BrainStore(defaults: UserDefaults(suiteName: "tether-sample-\(UUID())")!, service: "io.tethermac.sample") : BrainStore()
        relays = sample ? RelayStore(defaults: UserDefaults(suiteName: "tether-sample-\(UUID())")!, secret: SampleSecret()) : RelayStore()
        let hook = Bundle.main.resourceURL?.appendingPathComponent("remote-hook") ?? URL(fileURLWithPath: "/nonexistent")
        let tools = Bundle.main.resourceURL?.appendingPathComponent("tether-tools") ?? URL(fileURLWithPath: "/nonexistent")
        var b: [Backend: any AgentBackend] = [.mac: MacBackend(brains: brains, chrome: chrome, memory: memory, routines: routines, toolsExecutable: tools, hookExecutable: hook, hookServer: macHookServer, askFirst: { Self.askFirst }, allowRisky: { Self.allowRisky })]
        b[.claudeCode] = ClaudeCodeBackend(hookExecutable: hook, hookServer: hookServer)
        b[.codex] = CodexBackend()
        backends = b
        coordinator = RequestCoordinator(backends: b, screenshots: Screenshotter(), folders: folders, usage: usage, askFirst: { Self.askFirst })
        pairing = PairingController(store: devices) { name in await Self.approvePhone(name) }
        model = MacModel(runtime: self)
    }

    func start() async throws {
        try await hookServer.start()
        try await macHookServer.start()
        try? await chrome.start()
        if ChromeSetup.isInstalled { try? ChromeSetup.install() }      // keep it up to date
        let (backends, folders, screen, name, brains, relays) = (self.backends, self.folders, self.screen, macName, self.brains, self.relays)
        server = HelperServer(identity: identity, macName: name, coordinator: coordinator, devices: devices, pairing: pairing,
                              screen: screen, injector: InputInjector(),
                              statusProvider: {
                                  var available: [Backend] = []
                                  for kind in Backend.allCases { if await backends[kind]?.isAvailable() == true { available.append(kind) } }
                                  return HelperStatus(macName: name, macReady: true, availableBackends: available, folders: folders.paths, busyRequestId: nil,
                                                      displays: await screen.displays(), viewing: false, controlling: false, problem: brains.problem,
                                                      brain: brains.current, brains: brains.available, otherName: brains.other.model,
                                                      relay: relays.url?.absoluteString)
                              }, usage: usage, setBrain: { b in if brains.available.contains(b) { brains.current = b } }, memory: memory)
        let model = self.model!
        let (memory, routines) = (self.memory, self.routines)
        await coordinator.setOnRevoke { owner in memory.forget(owner: owner); routines.remove(owner: owner) }
        await coordinator.setHandoff { [weak model] owner, chat in
            guard let model, !model.runtime.privateMode else { return nil }
            let allowed = Set(model.runtime.devices.all().map(\.publicKey).filter { model.syncPhones.contains($0.base64EncodedString()) })
            return model.store.handoff(chat, for: owner == RequestCoordinator.thisMac ? nil : owner, allowed: allowed)
        }
        await server.setDesk { [weak self, weak model] key, request in
            guard let self, let model, !self.privateMode, self.devices.contains(publicKey: key) else { return nil }
            return self.automations.snapshot(request, allowed: SharedAccess.load(key).manageRules == true,
                                             cards: model.store.cards)
        }
        await server.setLibrary { [weak model] key, incoming in
            guard let model, !model.runtime.privateMode, model.runtime.devices.contains(publicKey: key),
                  model.syncPhones.contains(key.base64EncodedString()) else { return nil }
            let ids = model.store.shareableChats(for: key)
            if model.store.mergeChanges(incoming.filter { ids.contains($0.chat) }) { model.flush() }
            return model.store.changes.filter { ids.contains($0.chat) }
        }
        await server.setHistoryProvider { [weak model] phone, known in
            guard let model, !model.runtime.privateMode, model.syncPhones.contains(phone.base64EncodedString()) else { return [] }
            return model.store.history(for: phone, excluding: known)
        }
        await coordinator.setObserver { e in await MainActor.run { model.handle(e) } }
        voice.onSpoken = { [weak self] said in self?.askFromVoice(said) }
        voice.onStart = { [coordinator] in Task { await coordinator.prepare(owner: RequestCoordinator.thisMac, chat: nil) } }
        talk = MacTalk(model: model)
        voice.talking = { [weak self] in self?.talk.isOn ?? false }
        voice.onTap = { [weak self] in self?.talk.toggle() }
        model.onCard = { [weak self] c in self?.talk.cardChanged(c) }
        voice.installHotKey()
        // Esc twice anywhere: stop what Tether is doing on this Mac, and stop listening.
        // Other apps' keys (needs Accessibility), and Tether's own windows.
        let escape: (NSEvent) -> Void = { [weak self] e in
            guard e.keyCode == 53, let self else { return }
            MainActor.assumeIsolated {
                guard self.esc.press(at: e.timestamp) else { return }
                self.talk.stop()
                Task { let stopped = await self.coordinator.stopMac(); if !stopped.isEmpty { NSSound(named: "Funk")?.play() } }
            }
        }
        escWatch = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: escape)
        escLocal = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in escape(e); return e }
        if let backend = backends[.mac] as? MacBackend {
            inputMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .mouseMoved, .leftMouseDragged, .scrollWheel, .keyDown]) { event in
                guard event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) == 0 else { return }
                backend.manualInput()
            }
        }
        updatePower()
        clock = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.runDueRoutines()
                self?.updatePower()
                self?.updates.checker.check()
            }
        }
        await server.setOnChange { [weak self] in await MainActor.run { self?.onChange?() } }
        if privateMode { await setPrivate(true) }
        _ = try await server.start(port: Self.port)
        updates.checker.setPaused(privateMode)
        if !privateMode { automations.start(); await useRelay() }
    }

    /// Connects to the relay in Settings (or stops, if there's none) and tells the phone about it.
    func useRelay() async {
        guard !privateMode else { return }
        relayRun += 1
        let run = relayRun
        relayHost?.stop(); relayHost = nil
        away.state = .off
        if let url = relays.url {
            let host = RelayHost(relay: url, token: relays.password, identity: identity) { [weak self] state in
                Task { @MainActor in if let self, self.relayRun == run { self.away.state = self.relayHost?.state ?? state } }
            }
            relayHost = host
            await server?.serve(host.connections)
            guard relayRun == run else { host.stop(); return }      // changed again meanwhile
            host.start()
        }
        await server?.pushStatus()
    }

    func stop() async {
        updates.checker.setPaused(true)
        clock?.invalidate()
        power.release()
        if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
        automations.stop(); talk?.stop()
        relayRun += 1
        relayHost?.stop(); relayHost = nil
        await server?.stop()
        await hookServer.stop()
        await macHookServer.stop()
        await chrome.stop()
    }

    /// Spoken on the Mac: asked like a typed request, shown in the bubble and in Chats.
    func askFromVoice(_ said: String) {
        guard !privateMode else { return }
        if ["go private", "private mode"].contains(said.lowercased().trimmingCharacters(in: .punctuationCharacters)) {
            Task { await setPrivate(true) }
            return
        }
        let before = Set(model.store.cards.map(\.id))
        model.store.newChat()
        Task {
            await model.send(said, backend: .mac, spoken: true)
            if let id = model.store.cards.first(where: { !before.contains($0.id) })?.id {
                VoicePanel.shared.show(voice, model: model, request: id)
                for _ in 0..<1200 where model.store.cards.first(where: { $0.id == id })?.isRunning ?? false { try? await Task.sleep(for: .milliseconds(250)) }
                VoicePanel.shared.hide(after: 12)
            }
        }
    }

    private func runDueRoutines() { guard !privateMode else { return }; for r in routines.due() { model.run(r) } }

    func setBrain(_ b: Brain) {
        brains.current = b
        Task { await server?.pushStatus() }
    }

    func openPairing() -> PairingPayload {
        pairing.open(macName: macName, host: NetworkAddress.best() ?? "127.0.0.1", port: Self.port, macKey: identity.publicKeyData)
    }

    func revoke(_ device: PairedDevice) async {
        SharedAccess.clear(device.publicKey)
        model.setSync(false, for: device.publicKey)
        TrustedActions.shared.revoke(owner: device.publicKey)
        await server.disconnect(publicKey: device.publicKey)   // refused from now on, even if the file write below fails
        do { try devices.remove(publicKey: device.publicKey) } catch {
            let a = NSAlert()
            a.messageText = "“\(device.name)” is blocked until Tether quits"
            a.informativeText = "Removing it from the saved list failed (\(error.localizedDescription)). Revoke it again after restarting."
            a.runModal()
        }
        onChange?()
    }

    static func approvePhone(_ name: String) async -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Allow “\(name)” to control this Mac?"
        a.informativeText = "This phone can send requests, start coding jobs in approved folders, view your screen and turn on mouse and keyboard control."
            + (askFirst ? " Ask Before Acting is on for supported assistant actions. It does not prompt for each remote click or keystroke." : " Ask Before Acting is off. The assistant can carry out actions without asking first.")
            + " Revoke this phone at any time from the Tether menu."
        a.addButton(withTitle: "Allow")
        a.addButton(withTitle: "Don't Allow")
        a.alertStyle = .warning
        return a.runModal() == .alertFirstButtonReturn
    }
}

/// Whether phones can reach this Mac away from home right now.
@MainActor @Observable
final class AwayStatus { var state: RelayHost.State = .off }

/// For pictures of the window, which never touch the Keychain.
private final class SampleSecret: SecretStoring, @unchecked Sendable { var value: String? }

enum NetworkAddress {
    /// The best address for the phone to reach this Mac: a private LAN IPv4 first, then Tailscale.
    static func best() -> String? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }
        var lan: [(String, String)] = [], tailnet: [String] = []
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let sa = p.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET),
                  (p.pointee.ifa_flags & UInt32(IFF_UP)) != 0, (p.pointee.ifa_flags & UInt32(IFF_LOOPBACK)) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            let name = String(cString: p.pointee.ifa_name)
            guard AddressFilter.isAllowed(ip) else { continue }
            if ip.hasPrefix("100.") { tailnet.append(ip) }
            else if ip.hasPrefix("192.168.") || ip.hasPrefix("10.") || ip.hasPrefix("172.") { lan.append((name, ip)) }
        }
        return lan.sorted { $0.0 < $1.0 }.first(where: { $0.0.hasPrefix("en") })?.1 ?? lan.first?.1 ?? tailnet.first
    }
}
