import SwiftUI
import UIKit
import Network
import RemoteCore
import RemoteClient

/// The app's state: identity, the paired Mac, the live session, and what the user picked.
@MainActor @Observable
final class AppModel {
    /// One model for the app and for Siri/Shortcuts (they run in the same process).
    static let shared = AppModel()

    let desk = PhoneDesk()
    let exchange = PhoneExchange()
    let store = ConversationStore()
    let macs: PairedMacStore
    let session: ClientSession
    let identityUnavailable: Bool
    @ObservationIgnored private(set) var jobs: JobWatch!
    var backend: Backend = .mac
    var folder: String?
    var pairingError: String?
    var isPairing = false
    var addingMac = false
    @ObservationIgnored private let histories = MacHistories(directory: AppModel.historyURL.deletingLastPathComponent().appendingPathComponent("Macs"))
    @ObservationIgnored private let paths = NWPathMonitor()
    var phoneInUse = false
    var canSwitch: Bool {
        !identityUnavailable && !isPairing && !phoneInUse && store.running.isEmpty && session.status?.viewing != true
    }
    /// The last pairing couldn't reach the Mac; often the Local Network switch in Settings.
    var unreachable = false
    /// A scanned or opened pairing link waiting for the user to confirm it.
    var pendingPair: PairingPayload?

    var mac: PairedMac? { identityUnavailable ? nil : (session.mac ?? macs.selected) }

    init() {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        #else
        let args: [String] = []
        #endif
        let defaults = UserDefaults.standard
        if args.contains("-resetState") { defaults.removePersistentDomain(forName: Bundle.main.bundleIdentifier ?? "") }
        macs = PairedMacStore(defaults: defaults)
        if args.contains("-resetState") {
            try? FileManager.default.removeItem(at: Self.historyURL)
            try? FileManager.default.removeItem(at: histories.directory)
        }
        store.historyLimit = 400
        try? histories.migrate(Self.historyURL, paired: macs.macs)
        let identity = try? KeychainIdentityStore(service: "io.tethermac.app", account: "identity").loadOrCreate()
        identityUnavailable = identity == nil
        // A locked Keychain must never lead to a new pairing or replace a known Mac.
        session = ClientSession(identity: identity ?? .generate(), macs: macs, store: store)
        jobs = JobWatch(model: self)
        guard !identityUnavailable else { return }
        store.onEdit = { [weak self] edit in
            self?.saveHistory()
            self?.session.pushEdits([edit])
        }
        paths.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in
                guard let self, !self.isPairing else { return }
                self.session.checkConnection()
            }
        }
        paths.start(queue: .main)
        session.willSelect = { [weak self] next in
            guard let self else { return }
            if let previous = self.session.mac { try self.histories.save(self.store, for: previous) }
            try self.histories.load(self.store, for: next)
            self.backend = self.store.messages.last?.backend ?? .mac
            self.folder = self.store.messages.last?.folder
        }
        session.onMessage = { [weak self] m in
            switch m {
            case .desk(let id, let snapshot): self?.desk.receive(id, snapshot)
            case .exchange(let id, let reply): self?.exchange.receive(id, reply)
            case .sharedChat, .historyTurns, .chatLibrary: self?.saveHistory()
            default: break
            }
            self?.jobs.heard(m)
        }
        if let i = args.firstIndex(of: "-pairURL"), i + 1 < args.count, let url = URL(string: args[i + 1]) {
            Task { await pair(url: url) }
        } else if let m = macs.selected {
            session.connect(to: m)
        }
    }

    var deviceName: String { UIDevice.current.name }

    static var historyURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("history.json")
    }

    func saveHistory() {
        if let m = session.mac { try? histories.save(store, for: m) }
    }

    func select(_ m: PairedMac) {
        guard canSwitch, macs.macs.contains(where: { $0.id == m.id }) else { return }
        let prior = session.mac
        if !session.connect(to: m), let prior { session.connect(to: prior) }
    }

    /// Waits briefly for the paired Mac (Siri may start the app cold).
    func waitUntilConnected(seconds: Double = 6) async -> Bool {
        guard let m = mac, !isPairing, !addingMac else { return false }
        if session.state != .connected, !session.connect(to: m) { return false }
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            guard !Task.isCancelled, !isPairing, session.mac?.id == m.id else { return false }
            if session.state == .connected { return true }
            try? await Task.sleep(for: .milliseconds(150))
        }
        return session.state == .connected && session.mac?.id == m.id && !isPairing
    }

    /// From a QR scan, pasted link or opened link: check it, then ask the user to confirm.
    func propose(url: URL) {
        guard !identityUnavailable else { return }
        guard let payload = PairingPayload(url: url) else { pairingError = "That isn't a Tether pairing code."; return }
        if let problem = PairingCheck.problem(host: payload.host) { pairingError = problem; return }
        pairingError = nil
        pendingPair = payload
    }

    func pair(url: URL) async {
        guard let payload = PairingPayload(url: url) else { pairingError = "That isn't a Tether pairing code."; return }
        await pair(payload)
    }

    func pair(_ payload: PairingPayload) async {
        pendingPair = nil
        guard canSwitch else { pairingError = "Finish any jobs, voice session, screen sharing or draft before switching Macs."; return }
        let old = mac
        if let problem = PairingCheck.problem(host: payload.host) { pairingError = problem; return }
        isPairing = true
        pairingError = nil
        unreachable = false
        defer {
            isPairing = false
            if pairingError != nil, let old { session.connect(to: old) }
        }
        do {
            if try await session.pair(with: payload, deviceName: deviceName) {
                pairingError = nil
                addingMac = false
                Haptics.success()
            } else {
                pairingError = "Pairing was refused. The code may have expired, been used already, or the Mac said no. Make a new code on the Mac and try again."
                Haptics.warning()
            }
        } catch PairingError.unreachable {
            unreachable = true
            pairingError = "Couldn't reach \(payload.macName) at \(payload.host). In Settings, make sure Local Network is on for Tether. Both devices need to be on the same Wi-Fi, with Tether open on the Mac."
            Haptics.warning()
        } catch {
            pairingError = "Found \(payload.macName), but pairing didn't finish. Make a new code on the Mac and scan it again."
            Haptics.warning()
        }
    }

    func unpair() {
        guard !isPairing else { return }
        if let m = mac { macs.remove(m); try? histories.remove(m) }
        session.forget()
        store.clearAll()
        folder = nil
        backend = .mac
        if let next = macs.selected { session.connect(to: next) }
    }

    /// Lets the Mac get ready for what's coming in this chat.
    func getReady() async {
        guard backend == .mac, session.state == .connected else { return }
        await session.send(.getReady(chat: store.currentChat))
    }

    /// Asks, and says which request it became.
    func sendForId(_ text: String) async -> UUID? {
        // Track this exact request, even if another job starts or finishes during the send.
        await session.ask(text, backend: backend, folder: backend == .mac ? nil : folder, spoken: true)
    }

    func send(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        Haptics.tap()
        jobs.askPermission()
        await session.ask(trimmed, backend: backend, folder: backend == .mac ? nil : folder)
    }

    // MARK: Chats

    func newChat() { store.newChat(); saveHistory(); Task { await getReady() } }

    func open(_ chat: Chat) {
        store.currentChat = chat.id
        backend = chat.backend
        folder = chat.folder
        saveHistory()
    }

    func retry(_ card: RequestCard) async {
        Haptics.tap()
        await session.ask(card.text, backend: card.backend, folder: card.folder)
    }

    var needsFolder: Bool { backend != .mac && folder == nil }

    var availableBackends: [Backend] { session.status?.availableBackends ?? [.mac] }

    var folders: [String] { session.status?.folders ?? [] }
}

extension Backend {
    var title: String {
        switch self {
        case .mac: "Your Mac"
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        }
    }

    var symbol: String {
        switch self {
        case .mac: "macbook"
        case .claudeCode: "chevron.left.forwardslash.chevron.right"
        case .codex: "terminal"
        }
    }
}
