import AppKit
import SwiftUI
import Combine
import RemoteCore
import RemoteClient
import HelperCore

/// Tether's own window on the Mac: every conversation, asking from here, routines, memory and settings.
@MainActor
enum MainWindow {
    private static var window: NSWindow?
    private static var closing: NSObjectProtocol?

    static func show(runtime: HelperRuntime, pane: Pane? = nil) {
        let w = window ?? NSWindow(contentRect: NSRect(origin: .zero, size: WindowGeometry.initial), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        if window == nil {
            w.title = "Tether"
            w.titlebarAppearsTransparent = true
            w.toolbarStyle = .unified
            let host = NSHostingController(rootView: MainView(runtime: runtime, model: runtime.model, start: pane ?? .chats))
            // Long forms scroll inside the window. Switching panes must never raise its minimum.
            host.sizingOptions = []
            w.contentViewController = host
            w.isReleasedWhenClosed = false
            if !w.setFrameUsingName("Tether") {
                w.setContentSize(WindowGeometry.initial)
                w.center()
            }
            w.setFrameAutosaveName("Tether")
            closing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
                _ = MainActor.assumeIsolated { NSApp.setActivationPolicy(.accessory) }        // back to the menu bar only
            }
        }
        if !w.styleMask.contains(.fullScreen), let visible = (w.screen ?? NSScreen.main)?.visibleFrame {
            w.minSize = WindowGeometry.fit(.zero, in: visible).size
            let fitted = WindowGeometry.fit(w.frame, in: visible)
            if fitted != w.frame { w.setFrame(fitted, display: true) }
        }
        window = w
        if let pane { runtime.model.pane = pane }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }
}

enum Pane: String, Hashable {
    case chats, routines, memory, settings, automations, agents

    var tip: (icon: String, title: String, detail: String) {
        switch self {
        case .chats: ("waveform", "Talk hands-free", "Press ⌃⌥T and say “Open Notes”. Keep talking for follow-ups. Press Esc twice to stop.")
        case .routines: ("clock", "Make a schedule", "Choose + to set a time, or ask “Every weekday at 9, show my calendar”. Your Mac needs to be awake.")
        case .memory: ("brain.head.profile", "Check what Tether remembers", "Search for a fact to edit or forget it. Use temporary memory for details you only need today.")
        case .settings: ("iphone", "Connect your iPhone", "Choose Phones & Folders to pair your iPhone and turn on Sync chat history for that device.")
        case .automations: ("bolt", "Choose a trigger", "Try “Watch my downloads”. Review each automation here and pause it when you’re done.")
        case .agents: ("terminal", "Start a coding job", "Allow a project in Phones & Folders, then choose New job. Select two finished results to compare them.")
        }
    }
}

extension Notification.Name {
    static let tetherLinkChanged = Notification.Name("Tether.linkChanged")
}

/// Show a non-blocking hint once per pane. The toolbar can bring it back.
private struct PaneHint: View {
    let pane: Pane
    let showPhones: () -> Void
    @Binding var replay: Bool
    @AppStorage private var seen: Bool

    init(pane: Pane, replay: Binding<Bool>, showPhones: @escaping () -> Void) {
        self.pane = pane
        self.showPhones = showPhones
        _replay = replay
        _seen = AppStorage(wrappedValue: false, "didSeeHint." + pane.rawValue)
    }

    var body: some View {
        if !seen || replay {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: pane.tip.icon).font(.title3).frame(width: 26, height: 28)
                VStack(alignment: .leading, spacing: 3) {
                    Text(pane.tip.title).font(.headline)
                    Text(pane.tip.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if pane == .settings || pane == .agents {
                        Button("Open Phones & Folders") { close(); showPhones() }.buttonStyle(.link)
                    }
                }
                Spacer(minLength: 4)
                Button("Dismiss tip", systemImage: "xmark", action: close)
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary).help("Dismiss tip")
            }
            .padding(12).background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 14))
            .padding(.horizontal, 18).padding(.top, 8)
            .onDisappear { seen = true }
        }
    }

    private func close() { seen = true; replay = false }
}

struct MainView: View {
    let runtime: HelperRuntime
    @Bindable var model: MacModel
    @State var start: Pane
    @AppStorage("privateMode") private var paused = false
    private var selected: Pane {
        get { model.pane }
        nonmutating set { model.pane = newValue }
    }
    @State private var connectedPhone: String?
    @State private var showTip = false

    private func openPhones() {
        model.settingsTab = 2
        selected = .settings
    }

    @State private var query = ""
    @State private var collection: ChatFolder = .inbox
    @State private var renaming: UUID?
    @State private var newTitle = ""


    @MainActor private func shareChat(_ chat: Chat) async {
        guard let server = runtime.server, !paused else { return }
        let turns = model.store.cards.compactMap { card -> ChatExcerpt? in
            guard card.chat == chat.id, card.backend == .mac, card.from == nil, card.status == .done,
                  let answer = card.answer else { return nil }
            return ChatExcerpt(question: card.text, answer: answer)
        }.suffix(20)
        let alert = NSAlert()
        guard !turns.isEmpty, turns.allSatisfy({ $0.question.utf8.count + $0.answer.utf8.count <= 16000 }) else {
            alert.messageText = "Choose a completed Mac conversation with shorter messages."
            alert.runModal()
            return
        }
        guard let recipient = await server.handoffTarget else {
            alert.messageText = "Connect your iPhone to Tether first."
            alert.runModal()
            return
        }
        alert.messageText = "Send a text copy to \(recipient.name)?"
        alert.informativeText = "“\(chat.title.prefix(75))”\n\nSend the latest \(turns.count) completed Mac requests and answers to the Chats list on this iPhone. Excludes screenshots, steps and requests from phones. Requires the updated iPhone app.\n\nDevice code  \(recipient.fingerprint)"
        alert.addButton(withTitle: "Send copy")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn, !paused else { return }
        if !(await server.share(Array(turns), with: recipient)) {
            let failure = NSAlert()
            failure.messageText = "The connection changed. Check the iPhone and try again."
            failure.runModal()
        }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { selected }, set: { if let p = $0 { selected = p } })) {
                Section {
                    Label("Chats", systemImage: "bubble.left.and.bubble.right").tag(Pane.chats)
                    Label("Agents", systemImage: "terminal").tag(Pane.agents)
                    Label("Automations", systemImage: "bolt.horizontal.circle").tag(Pane.automations)
                    Label("Routines", systemImage: "clock.arrow.circlepath").tag(Pane.routines)
                    Label("Memory", systemImage: "brain.head.profile").tag(Pane.memory)
                    Label("Settings", systemImage: "gearshape").tag(Pane.settings)
                }
                if selected == .chats {
                    Section("Conversations") {
                        Picker("Show conversations", selection: $collection) {
                            ForEach(ChatFolder.allCases) { item in
                                Label(item.rawValue, systemImage: item.symbol).tag(item)
                            }
                        }.labelsHidden().pickerStyle(.segmented)
                        ForEach(model.store.listed(in: collection, query: query)) { chat in
                            Button {
                                if collection == .trash {
                                    model.store.edit(chat.id, .trash, "0")
                                    collection = chat.isArchived ? .archive : .inbox
                                }
                                model.store.currentChat = chat.id
                                model.backend = chat.backend
                                model.folder = chat.folder
                            } label: { ChatRow(chat: chat, from: model.store.cards.last { $0.chat == chat.id }?.from, current: chat.id == model.store.currentChat) }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    if collection != .trash && chat.backend == .mac && !chat.isRunning {
                                        Button("Send text copy to iPhone…") { Task { await shareChat(chat) } }
                                    }
                                    ChatActions(store: model.store, chat: chat, folder: collection) {
                                        newTitle = chat.title
                                        renaming = chat.id
                                    }
                                }
                        }
                    }
                }
            }
            .alert("Rename conversation", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Title", text: $newTitle)
                Button("Save") {
                    if let renaming { model.store.edit(renaming, .title, String(newTitle.prefix(100))) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Leave the title blank to use the first message.") }
            .searchable(text: $query, placement: .sidebar, prompt: "Search conversations")
            .safeAreaInset(edge: .bottom, spacing: 0) { SidebarUpdate(updates: runtime.updates) }
            .navigationSplitViewColumnWidth(min: 220, ideal: 260)
        } detail: {
            VStack(spacing: 0) {
                PaneHint(pane: selected, replay: $showTip, showPhones: openPhones).id(selected)
                switch selected {
                case .chats: ChatPane(model: model)
                case .routines: RoutinesPane(model: model)
                case .automations: AutomationPane(model: model)
                case .agents: AgentsPane(model: model)
                case .memory: SmartMemoryPane(model: model)
                case .settings: SettingsPane(runtime: runtime, selection: $model.settingsTab)
                }
            }
            .frame(minHeight: 0, maxHeight: .infinity)
            .toolbar {
                ToolbarItem {
                    Button(action: openPhones) {
                        Label(connectedPhone.map { "\($0) connected" } ?? "Phone & sync",
                              systemImage: connectedPhone == nil ? "iphone" : "iphone.radiowaves.left.and.right")
                            .labelStyle(.titleAndIcon).lineLimit(1).truncationMode(.middle)
                            .frame(maxWidth: 170)
                    }.help("Open Phones & Folders to pair an iPhone or sync your chat history")
                }
                ToolbarItem {
                    Button("Show a tip", systemImage: "questionmark.circle") { showTip.toggle() }
                        .help("Show a tip for this page")
                }
            }
        }
        .frame(minHeight: 0, maxHeight: .infinity)
        .disabled(paused)
        .overlay {
            if paused {
                ZStack {
                    Color(nsColor: .windowBackgroundColor)
                    ContentUnavailableView {
                        Label("Private mode", systemImage: "lock.shield")
                    } description: {
                        Text("Voice, remote access and jobs are paused.")
                    } actions: {
                        Button("Resume Tether") { Task { await runtime.setPrivate(false) } }
                    }
                }
            }
        }
        .overlay { OrbitSplash() }
        .onAppear { selected = start }
        .onChange(of: selected) { showTip = false }
        .task { connectedPhone = await runtime.server?.activePhoneName }
        .onReceive(NotificationCenter.default.publisher(for: .tetherLinkChanged)) { event in
            connectedPhone = event.object as? String
        }
    }
}

private struct ChatRow: View {
    let chat: Chat, from: String?, current: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                if chat.isPinned { Image(systemName: "pin.fill").font(.caption).foregroundStyle(.secondary) }
                Text(chat.title).font(.body.weight(current ? .semibold : .regular)).lineLimit(1)
                Spacer()
                if chat.isRunning { ProgressView().controlSize(.mini) }
            }
            Text([from.map { "From \($0)" }, chat.date.formatted(.relative(presentation: .named))].compactMap { $0 }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 7).padding(.horizontal, 8)
        .background(Color.orange.opacity(current ? 0.12 : 0), in: .rect(cornerRadius: 10))
        .contentShape(.rect)
    }
}

// MARK: Chat

struct ChatPane: View {
    @Bindable var model: MacModel
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if model.store.messages.isEmpty {
                ScrollView {
                    VStack(spacing: 12) {
                        if model.backend == .mac {
                            MacWelcome(model: model)
                        } else {
                            ChatWelcome(backend: model.backend,
                                        title: "What should \(model.backend == .codex ? "Codex" : "Claude Code") work on?",
                                        enabled: running == nil && model.folder != nil) { text in
                                Task { await model.send(text) }
                            }
                            if model.folder == nil {
                                Text("Choose a folder in the agent menu below.").foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity)
                }
                .frame(maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 22) {
                            ForEach(model.store.messages) { card in MacMessage(card: card, model: model).id(card.id) }
                            Color.clear.frame(height: 1).id("end")
                        }
                        .padding(24)
                        .frame(maxWidth: 760)
                        .frame(maxWidth: .infinity)
                    }
                    .onChange(of: model.store.messages) { withAnimation { proxy.scrollTo("end") } }
                    .onChange(of: model.store.currentChat) { proxy.scrollTo("end") }
                    .onAppear { proxy.scrollTo("end") }
                }
            }
            composer
        }
        .background {
            RadialGradient(colors: [.primary.opacity(model.store.messages.isEmpty ? 0.045 : 0.015), .clear],
                           center: .top, startRadius: 0, endRadius: 490).ignoresSafeArea()
        }
        .toolbar {
            ToolbarItem { Button("New Chat", systemImage: "square.and.pencil") { model.store.newChat(); focused = true }.keyboardShortcut("n") }
        }
    }

    private var running: UUID? { model.store.activeRequestId }

    @ViewBuilder private var composer: some View {
        HStack(alignment: .bottom, spacing: 10) {
            Menu {
                Picker("Who does it", selection: $model.backend) {
                    Label("Your Mac", systemImage: "macbook").tag(Backend.mac)
                    Label("Claude Code", systemImage: "chevron.left.forwardslash.chevron.right").tag(Backend.claudeCode)
                    Label("Codex", systemImage: "terminal").tag(Backend.codex)
                }
                if model.backend != .mac {
                    Picker("Folder", selection: $model.folder) {
                        ForEach(model.runtime.folders.paths, id: \.self) { Text(($0 as NSString).lastPathComponent).tag(Optional($0)) }
                    }
                }
            } label: { Image(systemName: model.backend == .mac ? "macbook" : "chevron.left.forwardslash.chevron.right") }
                .menuStyle(.borderlessButton).fixedSize().help("Who does it")
            TextField(model.backend == .mac ? "Ask your Mac" : "Ask \(model.backend == .codex ? "Codex" : "Claude Code") in \(model.folder.map { ($0 as NSString).lastPathComponent } ?? "a folder")", text: $draft, axis: .vertical)
                .textFieldStyle(.plain).lineLimit(1...6).focused($focused)
                .onSubmit(send)
            if model.backend == .mac { ScreenAreaButton(model: model) }
            if model.backend == .mac, draft.isEmpty, let talk = model.runtime.talk {
                Button { talk.toggle() } label: {
                    Image(systemName: talk.isOn ? "waveform.circle.fill" : "waveform")
                        .font(.system(size: 16, weight: .semibold)).foregroundStyle(.primary)
                        .frame(width: 30, height: 26).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(talk.isOn ? "Stop listening" : "Talk hands-free")
                .help(talk.isOn ? "Stop listening" : "Talk hands-free (⌃⌥T)")
            }
            if let running {
                Button("Stop", systemImage: "stop.fill") { model.stop(running) }.labelStyle(.iconOnly).buttonStyle(.borderless).help("Stop")
            } else {
                Button("Send", systemImage: "arrow.up.circle.fill", action: send).labelStyle(.iconOnly).font(.title2).buttonStyle(.borderless)
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || (model.backend != .mac && model.folder == nil))
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .onAppear { focused = true }
        .padding(.horizontal, 20)
        .frame(maxWidth: 800)
        .padding(.bottom, 8)
        if model.backend == .mac {
            Text(model.runtime.talk?.isOn == true ? "Press Esc twice to stop voice and Mac control" : "Tap ⌃⌥T to talk hands-free  ·  Hold for one request")
                .font(.caption).foregroundStyle(.secondary).padding(.bottom, 12)
        }
    }

    private func send() {
        let t = draft
        guard !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, running == nil,
              model.backend == .mac || model.folder != nil else { return }
        draft = ""
        Task { await model.send(t) }
    }
}

private struct MacMessage: View {
    let card: RequestCard
    let model: MacModel
    @State private var stepsOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Spacer(minLength: 80)
                VStack(alignment: .trailing, spacing: 4) {
                    Text(card.text).padding(.horizontal, 14).padding(.vertical, 9)
                        .background(Color.primary.opacity(0.075), in: .rect(cornerRadius: 16)).foregroundStyle(.primary).textSelection(.enabled)
                    if let from = card.from { Text("From \(from)").font(.caption2).foregroundStyle(.secondary) }
                }
            }
            HStack(spacing: 7) {
                OrbitBadge(working: card.isRunning && card.question == nil)
                    .frame(width: 23, height: 23).clipShape(.rect(cornerRadius: 5))
                Text("Tether").font(.callout.weight(.semibold))
                Text(card.createdAt, format: .dateTime.hour().minute()).font(.caption).foregroundStyle(.secondary)
            }
            if !card.steps.isEmpty {
                DisclosureGroup(isExpanded: $stepsOpen) {
                    VStack(alignment: .leading, spacing: 3) { ForEach(Array(card.steps.suffix(40).enumerated()), id: \.offset) { Text($1).font(.callout).foregroundStyle(.secondary) } }
                } label: { Text("\(card.steps.count) step\(card.steps.count == 1 ? "" : "s")").font(.callout).foregroundStyle(.secondary) }
                .frame(maxWidth: 520, alignment: .leading)
            }
            if card.isRunning, card.question == nil { HStack(spacing: 8) { ProgressView().controlSize(.small); Text(card.steps.last ?? "Working…").foregroundStyle(.secondary) } }
            if let q = card.question {
                VStack(alignment: .leading, spacing: 10) {
                    Label(q.text, systemImage: "hand.raised.fill").font(.headline)
                    if let d = q.detail { Text(d).font(.system(.callout, design: .monospaced)).textSelection(.enabled).padding(8).background(.quaternary, in: .rect(cornerRadius: 8)) }
                    HStack {
                        if q.kind == .confirm {
                            Button("Deny") { model.answer(card, q, "n") }
                            Button("Allow") { model.answer(card, q, "y") }.buttonStyle(.borderedProminent)
                        } else {
                            ForEach(Array(q.options.enumerated()), id: \.offset) { i, o in
                                Button(o) { model.answer(card, q, String(i)) }.buttonStyle(i == 0 ? AnyButtonStyle(.borderedProminent) : AnyButtonStyle(.bordered))
                            }
                        }
                    }
                    .controlSize(.large)
                }
                .padding(16).background(.background.secondary, in: .rect(cornerRadius: 16))
                .frame(maxWidth: 560, alignment: .leading)
            }
            if let a = card.answer {
                Text((try? AttributedString(markdown: a, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(a))
                    .font(.system(size: 14)).lineSpacing(4).textSelection(.enabled).frame(maxWidth: 600, alignment: .leading)
            }
            if let jpeg = card.screenshot, let img = NSImage(data: jpeg) {
                Image(nsImage: img).resizable().scaledToFit().frame(maxWidth: 420).clipShape(.rect(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary))
            }
        }
    }
}

private struct AnyButtonStyle: PrimitiveButtonStyle {
    let make: (PrimitiveButtonStyleConfiguration) -> AnyView
    init<S: PrimitiveButtonStyle>(_ s: S) { make = { AnyView(Button($0).buttonStyle(s)) } }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}

// MARK: Routines

struct RoutinesPane: View {
    let model: MacModel
    @State private var routines: [Routine] = []
    @State private var editing: Routine?

    var body: some View {
        Form {
            Section {
                if routines.isEmpty { Text("Nothing yet. Add one here, or just ask: “Every weekday at 8:30, tell me what's on my calendar.”").foregroundStyle(.secondary) }
                ForEach(routines) { r in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.name).font(.body.weight(.semibold))
                            Text("\(r.when): \(r.ask)").font(.callout).foregroundStyle(.secondary).lineLimit(2)
                            if let last = r.lastRun { Text("Last ran \(last.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(.tertiary) }
                        }
                        Spacer()
                        Button("Run Now") { model.run(r); model.store.currentChat = r.id; model.pane = .chats }
                        Button("Edit") { editing = r }
                        Toggle("On", isOn: Binding(get: { r.on }, set: { var x = r; x.on = $0; model.runtime.routines.save(x); reload() })).labelsHidden().toggleStyle(.switch)
                    }
                    .contextMenu { Button("Delete", role: .destructive) { model.runtime.routines.remove(r.id); reload() } }
                }
            } header: { Text("Routines") } footer: { Text("They run while your Mac is awake and Tether is open. Results go to Chats and appear as a notification.") }
        }
        .formStyle(.grouped)
        .toolbar { ToolbarItem { Button("Add Routine", systemImage: "plus") { editing = Routine(name: "", ask: "", hour: 8, minute: 30, days: [2, 3, 4, 5, 6]) } } }
        .sheet(item: $editing) { r in RoutineEditor(routine: r) { saved in model.runtime.routines.save(saved); MacModel.askForNotifications(); reload() } }
        .onAppear(perform: reload)
    }

    private func reload() { routines = model.runtime.routines.all }
}

private struct RoutineEditor: View {
    @State var routine: Routine
    let save: (Routine) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            TextField("Name", text: $routine.name, prompt: Text("Morning briefing"))
            TextField("What to do", text: Binding(get: { routine.ask }, set: { routine.ask = String($0.prefix(Routine.maxAsk)) }), prompt: Text("Tell me what's on my calendar today"), axis: .vertical).lineLimit(2...4)
            DatePicker("Time", selection: Binding(get: { Calendar.current.date(from: DateComponents(hour: routine.hour, minute: routine.minute)) ?? Date() },
                                                 set: { let c = Calendar.current.dateComponents([.hour, .minute], from: $0); routine.hour = c.hour ?? 8; routine.minute = c.minute ?? 0 }),
                       displayedComponents: .hourAndMinute)
            HStack {
                Text("Days")
                Spacer()
                ForEach(1...7, id: \.self) { d in
                    Toggle(Calendar.current.veryShortWeekdaySymbols[d - 1], isOn: Binding(get: { routine.days.isEmpty || routine.days.contains(d) }, set: { on in
                        var days = routine.days.isEmpty ? Set(1...7) : routine.days
                        if on { days.insert(d) } else { days.remove(d) }
                        routine.days = days.count == 7 ? [] : days
                    })).toggleStyle(.button)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save(routine); dismiss() }.disabled(routine.name.trimmingCharacters(in: .whitespaces).isEmpty || routine.ask.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }
}

// MARK: Settings

struct SettingsPane: View {
    let runtime: HelperRuntime
    static let updatesTab = 5
    @Binding var tab: Int

    init(runtime: HelperRuntime, selection: Binding<Int>) {
        self.runtime = runtime
        _tab = selection
    }

    // Fixed tab for the offscreen documentation view.
    init(runtime: HelperRuntime, tab: Int) { self.init(runtime: runtime, selection: .constant(tab)) }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Settings section", selection: $tab) {
                Text("Brain").tag(0); Text("Permissions").tag(1); Text("Phones & Folders").tag(2); Text("Usage").tag(3); Text("Voice").tag(4)
                Text("Updates").tag(Self.updatesTab)
            }
            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 640).padding(14)
            switch tab {
            case 0: ScrollView { BrainView(runtime: runtime).frame(maxWidth: .infinity) }
            case 1: SetupView(runtime: runtime, onClose: nil)
            case 2: PhonesView(runtime: runtime)
            case 4: Form { VoiceSettings() }.formStyle(.grouped)
            case Self.updatesTab: UpdatesPane(updates: runtime.updates)
            default: UsageView(usage: runtime.usage)
            }
        }
    }
}

/// Reaching this Mac when the phone isn't on the same Wi-Fi.
private struct AwaySection: View {
    let runtime: HelperRuntime
    @State private var address = ""
    @State private var password = ""
    @State private var on = false
    @State private var problem: String?

    var body: some View {
        Section {
            TextField("Relay address", text: $address, prompt: Text("tether-relay.you.workers.dev"))
            SecureField("Password", text: $password, prompt: Text(on ? "Unchanged" : "If your relay has one"))
            HStack {
                Text(problem ?? status).font(.callout).foregroundStyle(problem == nil ? Color.secondary : .red)
                Spacer()
                if on { Button("Turn Off") { runtime.relays.turnOff(); password = ""; apply() } }
                Button(on ? "Update" : "Turn On", action: save).disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        } header: { Text("Away from Home") } footer: {
            Text("A relay passes messages between your phone and this Mac when they aren't on the same Wi-Fi. It can't read them. Connect your phone once at home after turning this on. This Mac has to be awake.")
        }
        .onAppear(perform: load)
    }

    private var status: String {
        switch runtime.away.state {
        case .off: "Off. Your phone works on the same Wi-Fi."
        case .connecting: "Connecting to the relay…"
        case .online: "On. Your phone can reach this Mac from anywhere."
        case .unreachable: "Can't connect. Check the address and password. Still trying…"
        }
    }

    private func load() { on = runtime.relays.url != nil; address = runtime.relays.url?.host() ?? address
        if let u = runtime.relays.url, u.scheme == "ws" || u.port != nil { address = u.absoluteString } }

    private func save() {
        guard runtime.relays.save(address: address, password: password) else {
            problem = "That isn't a relay address. It looks like tether-relay.you.workers.dev."
            return
        }
        password = ""
        apply()
    }

    private func apply() { problem = nil; load(); Task { await runtime.useRelay() } }
}

private struct PhonesView: View {
    let runtime: HelperRuntime
    @State private var phones: [PairedDevice] = []
    @State private var folders: [String] = []

    var body: some View {
        Form {
            Section("Phones") {
                ForEach(phones, id: \.publicKey) { p in
                    HStack {
                        VStack(alignment: .leading) { Text(p.name); Text("Paired \(p.pairedAt.formatted(date: .abbreviated, time: .omitted))").font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        Toggle("Sync chat history", isOn: Binding(
                            get: { runtime.model.syncPhones.contains(p.publicKey.base64EncodedString()) },
                            set: { runtime.model.setSync($0, for: p.publicKey) }
                        )).toggleStyle(.switch)
                        Button("Revoke", role: .destructive) { Task { await runtime.revoke(p); reload() } }
                    }
                    SharingControls(phone: p.publicKey)
                }
                if phones.isEmpty {
                    Text("Pair your iPhone to use your Mac remotely. After pairing, you can enable Sync chat history here.").foregroundStyle(.secondary)
                } else {
                    Text("Sync shares recent Mac chat text with the selected phone, including past conversations. Changes to shared chats, including moves to Trash, sync as well. Coding jobs and screenshots stay on their original device. Turning sync off leaves existing copies in place.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Button("Pair a Phone…") { PairingWindow.show(runtime: runtime) }
            }
            AvailabilitySettings(runtime: runtime)
            AwaySection(runtime: runtime)
            Section {
                ForEach(folders, id: \.self) { f in
                    HStack { Text((f as NSString).abbreviatingWithTildeInPath); Spacer(); Button("Remove") { try? runtime.folders.remove(f); Task { await runtime.server?.pushStatus() }; reload() } }
                }
                Button("Add Folder…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.prompt = "Allow Folder"
                    if panel.runModal() == .OK, let url = panel.url { try? runtime.folders.add(url.path); Task { await runtime.server?.pushStatus() }; reload() }
                }
            } header: { Text("Folders for Claude Code and Codex") } footer: { Text("Coding jobs only ever run in these.") }
        }
        .formStyle(.grouped)
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: .tetherLinkChanged)) { _ in reload() }
    }

    private func reload() { phones = runtime.devices.all(); folders = runtime.folders.paths }
}

private struct MacWelcome: View {
    let model: MacModel

    private var talk: MacTalk? { model.runtime.talk }
    private var listening: Bool { talk?.phase == .listening }

    private var headline: String {
        guard let talk else { return "What should your Mac do?" }
        switch talk.phase {
        case .off: return "What should your Mac do?"
        case .starting: return "Starting voice…"
        case .working: return "Working on it…"
        case .speaking: return "Speaking…"
        case .listening:
            if let wake = talk.wake, talk.wakeUntil == nil { return "Say “Hey \(wake.name)”" }
            return talk.heard.isEmpty ? "Listening…" : talk.heard
        }
    }

    var body: some View {
        VStack(spacing: 22) {
            OrbitBadge(working: talk?.phase == .working, listening: listening, level: talk?.level ?? 0)
                .frame(width: 76, height: 76)
                .clipShape(.rect(cornerRadius: 18, style: .continuous))
                .shadow(color: .black.opacity(0.12), radius: 12, y: 6)
            Text(headline).font(.system(.title, design: .rounded, weight: .semibold))
                .multilineTextAlignment(.center).lineLimit(3)
            if let talk {
                Button {
                    if talk.isOn { talk.stop() } else { talk.toggle() }
                } label: {
                    Label(talk.isOn ? "Stop listening" : "Talk to Tether", systemImage: talk.isOn ? "stop.fill" : "waveform")
                        .font(.headline).padding(.vertical, 4).padding(.horizontal, 10)
                }
                .buttonStyle(.glassProminent).tint(.primary)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text("Try a request").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    .padding(.leading, 12).padding(.bottom, 6)
                idea("calendar", "What’s on my calendar today?")
                idea("doc.text.magnifyingglass", "Find the file I edited yesterday")
                idea("rectangle.split.2x1", "Put Safari on the left and Notes on the right")
            }
            if let chat = model.store.listed(in: .inbox, query: "").filter({ $0.backend == .mac }).max(by: { $0.date < $1.date }) {
                Button {
                    model.store.currentChat = chat.id
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "clock.arrow.circlepath")
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Resume recent chat").font(.caption).foregroundStyle(.secondary)
                            Text(chat.title).lineLimit(1)
                        }
                        Spacer()
                        Image(systemName: "arrow.right").font(.caption)
                    }
                    .padding(12).background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 14))
                }.buttonStyle(.plain)
            }
        }
        .padding(.top, 12)
        .frame(maxWidth: 448)
    }

    private func idea(_ symbol: String, _ text: String) -> some View {
        Button {
            Task { await model.send(text, backend: .mac) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol).frame(width: 22)
                Text(text).multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(.secondary)
            }.padding(.vertical, 10).padding(.horizontal, 12).contentShape(.rect)
        }.buttonStyle(.plain).help("Run this request")
    }
}
