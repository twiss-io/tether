import AppKit
import RemoteCore
import RemoteClient
import HelperCore
import UserNotifications

/// Everything the Mac window shows: every conversation (from the phone and from here), and asking from here.
@MainActor @Observable
final class MacModel {
    let store = ConversationStore()
    var pane: Pane = .chats
    var settingsTab = 0
    @ObservationIgnored unowned let runtime: HelperRuntime
    private(set) var syncPhones = Set(UserDefaults.standard.stringArray(forKey: "historyPhones") ?? [])
    func setSync(_ enabled: Bool, for key: Data) {
        if enabled { syncPhones.insert(key.base64EncodedString()) }
        else { syncPhones.remove(key.base64EncodedString()) }
        UserDefaults.standard.set(Array(syncPhones), forKey: "historyPhones")
        Task { await runtime.server?.refreshHistory() }
    }
    var backend: Backend = .mac
    var folder: String?
    /// Routine chats, so their results can be announced.
    @ObservationIgnored private var routineChats: [UUID: String] = [:]
    @ObservationIgnored private var saving: Task<Void, Never>?
    /// Told whenever a request changes.
    @ObservationIgnored var onCard: ((RequestCard) -> Void)?

    init(runtime: HelperRuntime) {
        self.runtime = runtime
        store.historyLimit = 400
        try? store.load(from: HelperPaths.history)
        store.onEdit = { [weak self] _ in
            self?.flush()
            Task { [weak self] in await self?.runtime.server?.refreshHistory() }
        }
        for r in runtime.routines.all { routineChats[r.id] = r.name }
    }

    func handle(_ e: CoordinatorEvent) {
        switch e {
        case .started(let id, let text, let backend, let folder, let chat, let owner):
            let from = owner == RequestCoordinator.thisMac ? nil : owner.flatMap { runtime.devices.name(for: $0) } ?? "iPhone"
            store.addPending(id: id, text: text, backend: backend, folder: folder, chat: chat ?? UUID(), from: from, phoneOwner: from == nil ? nil : owner)
        case .message(let m):
            store.apply(m)
            if case .answer = m, !syncPhones.isEmpty {
                Task { await runtime.server?.refreshHistory() }
            }
            if let id = m.requestId, let c = store.cards.first(where: { $0.id == id }) { onCard?(c) }
            if case .answer(let id, _, let text, let status) = m, let card = store.cards.first(where: { $0.id == id }), let chat = card.chat, let name = routineChats[chat] {
                notify(title: status == .done ? name : "\(name) didn't work", body: text)
            }
        }
        saving?.cancel()
        saving = Task { try? await Task.sleep(for: .seconds(1)); try? store.save(to: HelperPaths.history) }
    }

    /// Saves now instead of in a second, so quitting never loses the last message.
    func flush() {
        saving?.cancel(); saving = nil
        try? store.save(to: HelperPaths.history)
    }

    func send(_ text: String, chat: UUID? = nil, backend: Backend? = nil, unattended: Bool = false, spoken: Bool = false, id: UUID = UUID()) async {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !runtime.privateMode, !t.isEmpty else { return }
        let kind = backend ?? self.backend, chat = chat ?? store.currentChat
        do {
            try await runtime.coordinator.start(id: id, text: t, backend: kind, folder: kind == .mac ? nil : folder, owner: RequestCoordinator.thisMac, chat: chat, unattended: unattended, spoken: spoken)
        } catch {
            store.addPending(id: id, text: t, backend: kind, folder: folder, chat: chat)
            store.fail(id: id, message: error is CoordinatorError ? HelperServer.describe(error as! CoordinatorError, kind) : "Couldn't start: \(error.localizedDescription)")
        }
    }

    func answer(_ card: RequestCard, _ q: PendingQuestion, _ value: String) {
        Task { await runtime.coordinator.answer(id: card.id, questionId: q.id, value: value, from: RequestCoordinator.thisMac) }
    }

    func stop(_ id: UUID) { Task { await runtime.coordinator.cancel(id: id, from: RequestCoordinator.thisMac) } }

    func run(_ r: Routine) {
        routineChats[r.id] = r.name
        runtime.routines.ran(r.id)
        Task { await send(r.ask, chat: r.id, backend: .mac, unattended: true) }
    }

    func notify(title: String, body: String) {
        let c = UNMutableNotificationContent()
        c.title = String(title.prefix(80)); c.body = String(body.prefix(240)); c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    nonisolated static func askForNotifications() { UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { @Sendable _, _ in } }
}
