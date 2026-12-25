import SwiftUI
import RemoteCore
import RemoteClient

@MainActor @Observable final class PhoneDesk {
    private(set) var snapshot: DeskSnapshot?
    private(set) var pending: UUID?
    private var deadline: Task<Void, Never>?
    var message: String?

    func reset() {
        deadline?.cancel()
        pending = nil; snapshot = nil; message = nil
    }

    func request(_ action: DeskRequest, via session: ClientSession) {
        guard pending == nil, session.state == .connected, let mac = session.mac?.id else { return }
        let id = UUID()
        pending = id; message = nil
        deadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            guard self?.pending == id else { return }
            self?.pending = nil
            self?.message = "No response. Check the connection and update Tether on your Mac."
        }
        Task { [weak self] in
            guard self?.pending == id, session.mac?.id == mac else { return }
            await session.send(.desk(id, action))
        }
    }

    func receive(_ id: UUID, _ result: DeskSnapshot) {
        guard pending == id else { return }
        deadline?.cancel(); pending = nil
        snapshot = result; message = result.problem
    }
}

struct RemoteRulesView: View {
    @Environment(AppModel.self) private var model
    @State private var creating = false
    private var desk: PhoneDesk { model.desk }

    var body: some View {
        List {
            if model.session.state != .connected {
                Label("Connect to your Mac to manage rules.", systemImage: "wifi.slash")
            } else if let rules = desk.snapshot?.rules {
                Section {
                    Button("New Mac alert", systemImage: "plus.circle.fill") { creating = true }
                        .confirmationDialog("Notify on your Mac when…", isPresented: $creating, titleVisibility: .visible) {
                            ForEach(AlertTrigger.allCases, id: \.self) { trigger in
                                Button(trigger.rawValue) { desk.request(.create(trigger), via: model.session) }
                            }
                        }
                } footer: { Text("Alerts run on your Mac while it’s awake. For schedules and app launches, use the builder on your Mac.") }
                Section("\(rules.filter(\.enabled).count) active · \(rules.count) total") {
                    ForEach(rules) { rule in
                        Toggle(isOn: Binding(get: { rule.enabled }, set: { desk.request(.toggle(rule.id, $0), via: model.session) })) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(rule.title).font(.headline)
                                Text(rule.detail).font(.subheadline).foregroundStyle(.secondary)
                                if let fired = rule.lastFire { Text("Last run \(fired, style: .relative) ago").font(.caption).foregroundStyle(.secondary) }
                            }.padding(.vertical, 6)
                        }.tint(Theme.good)
                    }
                }
            } else if desk.snapshot != nil {
                ContentUnavailableView("Allow automations", systemImage: "lock", description: Text("On your Mac, open Settings → Phones & Folders → Files, clipboard & automations and allow this phone to manage automations."))
            }
            if let message = desk.message { Text(message).foregroundStyle(.secondary) }
        }
        .disabled(desk.pending != nil)
        .navigationTitle("Automations")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if desk.pending != nil { ProgressView() }
                else { Button("Refresh", systemImage: "arrow.clockwise") { desk.request(.refresh, via: model.session) } }
            }
        }
        .task(id: model.session.state) { desk.request(.refresh, via: model.session) }
    }
}

struct DisplayPicker: View {
    @Environment(AppModel.self) private var model
    let open: (UInt32?) -> Void
    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                ZStack {
                    RoundedRectangle(cornerRadius: 30).fill(Theme.surface.gradient)
                    Image(systemName: "macbook.and.iphone").font(.system(size: 100, weight: .thin))
                }.frame(height: 184)
                Text(model.mac?.name ?? "Mac").font(.title2.bold())
                Text("Start in view only. Pinch to zoom or turn on Control to click, drag and type.").foregroundStyle(.secondary).multilineTextAlignment(.center)
                if model.session.state == .connected {
                    let screens = model.session.status?.displays ?? []
                    if screens.isEmpty { displayButton("View main display", id: nil) }
                    ForEach(screens) { screen in displayButton(screen.name, id: screen.id) }
                } else { Label("Mac offline", systemImage: "wifi.slash") }
            }.padding(24).frame(maxWidth: 580)
        }
        .frame(maxWidth: .infinity)
        .background { Backdrop() }
        .navigationTitle("Screen")
    }
    private func displayButton(_ name: String, id: UInt32?) -> some View {
        Button { open(id) } label: {
            Label(name, systemImage: "display").frame(maxWidth: .infinity).padding(.vertical, 8)
        }.buttonStyle(.borderedProminent).accessibilityIdentifier("screenButton")
    }
}

struct ActivityCentre: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let open: (Chat) -> Void

    var body: some View {
        let status = model.session.status
        let ids = status?.runningIds ?? []
        let desk = model.desk.snapshot
        NavigationStack {
            List {
                Section(model.mac?.name ?? "Mac") {
                    Label(model.session.state.label, systemImage: "laptopcomputer")
                    if status?.viewing == true { Label(status?.controlling == true ? "Controlling display" : "Viewing display", systemImage: "display") }
                    if let rules = desk?.rules { Label("\(rules.filter(\.enabled).count) active automations", systemImage: "bolt") }
                }
                Section("In progress") {
                    if ids.isEmpty { Text(status == nil ? "Waiting for your Mac" : "No active requests").foregroundStyle(.secondary) }
                    ForEach(ids, id: \.self) { id in
                        if let card = model.store.cards.first(where: { $0.id == id }) { row(card) }
                        else {
                            let name = desk?.jobs[id]?.title ?? "Mac task"
                            Label(desk?.waiting.contains(id) == true ? "\(name) · Waiting on another device" : "\(name) · Another device", systemImage: "desktopcomputer")
                        }
                    }
                }
                Section("Recent on this phone") {
                    ForEach(model.store.cards.reversed().filter { item in !item.isRunning && model.store.chats.contains(where: { chat in chat.id == item.chat }) }.prefix(12)) { card in row(card) }
                }
            }
            .navigationTitle("Activity")
            .toolbar { Button("Done") { dismiss() } }
            .task {
                while !Task.isCancelled {
                    model.desk.request(.refresh, via: model.session)
                    do { try await Task.sleep(for: .seconds(6)) } catch { return }
                }
            }
        }
    }

    private func row(_ card: RequestCard) -> some View {
        let chat = model.store.chats.first { $0.id == card.chat }
        return Button {
            if let chat { open(chat) }
        } label: {
            HStack {
                Image(systemName: card.question != nil ? "questionmark.circle.fill" : card.isRunning ? "hourglass" : card.status == .done ? "checkmark.circle" : "exclamationmark.circle")
                    .foregroundStyle(card.question != nil ? Color.orange : Theme.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text(card.text).lineLimit(2)
                    Text(card.question != nil ? "Needs approval" : card.status?.rawValue.capitalized ?? "Running").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(card.createdAt, style: .time).font(.caption).foregroundStyle(.secondary)
            }
        }.disabled(chat == nil)
    }
}
