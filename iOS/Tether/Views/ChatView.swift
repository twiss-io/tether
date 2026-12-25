import SwiftUI
import RemoteCore
import RemoteClient

/// The chat with your Mac.
struct ChatView: View {
    @Environment(AppModel.self) private var model
    @State private var speech = SpeechService()
    @State private var voice = VoiceChat(model: AppModel.shared)
    @Environment(\.scenePhase) private var scene
    @State private var draft = ""
    @State private var shortViewport = false
    @AppStorage("didSeePhoneTour") private var seenGuide = false
    @AppStorage("speakReplies") private var speakReplies = false
    @State private var showGuide = false
    @State private var showChats = false
    @State private var showSettings = false
    enum Page: Hashable { case home, screen, files, agents, rules }
    @State private var page = Page.home
    @State private var selectedDisplay: UInt32?
    @State private var activity = false
    @State private var blocked = false
    @State private var showScreen = false
    @FocusState private var typing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var home: some View {
        NavigationStack {
            conversation
                .background { Backdrop(glow: speech.isListening ? 0.45 + speech.level * 0.55 : voice.isOn ? 0.35 + voice.level * 0.6 : 0) }
                .safeAreaBar(edge: .bottom, spacing: 0) { bottom }
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
        }
    }

    private func openChat(_ chat: Chat) {
        guard draft.isEmpty || model.store.currentChat == chat.id else { blocked = true; return }
        model.open(chat)
        activity = false
        page = .home
    }

    private var tabs: some View {
        TabView(selection: $page) {
            Tab("Home", systemImage: "house", value: Page.home) { home }
            Tab("Screen", systemImage: "macbook", value: Page.screen) {
                NavigationStack {
                    DisplayPicker { id in selectedDisplay = id; showScreen = true }
                }
            }
            Tab("Files", systemImage: "folder", value: Page.files) { MacFilesView() }
            Tab("Agents", systemImage: "terminal", value: Page.agents) {
                NavigationStack { PhoneAgentDashboard(open: openChat) }
            }.badge(model.store.cards.filter { $0.backend != .mac && $0.question != nil }.count)
            Tab("Automations", systemImage: "bolt", value: Page.rules) {
                NavigationStack { RemoteRulesView() }
            }
        }
        .tabViewBottomAccessory {
            if page != .home {
            HStack {
                Button { activity = true } label: {
                    Label(activityLabel, systemImage: "waveform.path.ecg")
                        .font(.subheadline.bold()).contentTransition(.numericText())
                }
                Spacer()
                Button {
                    Haptics.tap()
                    page = .home
                    SurfaceLaunch.shared.open(.talk)
                } label: {
                    HStack(spacing: 6) {
                        OrbitBadge(working: false).frame(width: 30, height: 30)
                        Text("Talk").font(.headline)
                    }.frame(minHeight: 44)
                }.disabled(model.session.state != .connected || model.exchange.busy)
                .accessibilityLabel("Talk hands-free")
            }.buttonStyle(.plain).padding(.horizontal, 18)
            }
        }
    }

    private var activityLabel: String {
        let count = model.session.status?.runningIds?.count ?? 0
        return count > 0 ? "Activity · \(count) running" : "Activity"
    }

    var body: some View {
        tabs
        .onChange(of: page) {
            Haptics.tap()
            if page != .home {
                typing = false
                voice.stop()
                if speech.isListening { speech.cancel() }
            }
        }
        .onChange(of: model.session.state) { if model.session.state != .connected { model.desk.reset() } }
        .fullScreenCover(isPresented: $showScreen) { ScreenView(initialDisplay: selectedDisplay) }
        .sheet(isPresented: $activity) { ActivityCentre(open: openChat) }
        .alert("Finish your draft before changing chats", isPresented: $blocked) { Button("OK") {} }
        .sheet(isPresented: $showGuide) { TetherGuide() }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .sheet(isPresented: $showChats) { ChatsView() }
        .onChange(of: model.store.cards) { old, new in
            model.saveHistory()
            if voice.isOn { for c in new where !old.contains(c) { voice.cardChanged(c) } }
        }
        .onChange(of: voice.isOn || speech.isListening || page == .files || showScreen || !draft.isEmpty, initial: true) {
            model.phoneInUse = voice.isOn || speech.isListening || page == .files || showScreen || !draft.isEmpty
        }
        .onChange(of: activity || showScreen || showSettings || showChats || showGuide) { _, coveringChat in
            if coveringChat {
                voice.stop()
                if speech.isListening { speech.cancel() }
            }
        }
        .onChange(of: scene) {
            // Hold-to-talk shares the same AVAudioSession. Its cancel deactivates audio.
            if scene == .background, !voice.isOn { speech.cancel() }
            if scene != .inactive || voice.phase != .starting {
                voice.visibilityChanged(active: scene == .active)
            }
        }
        .onDisappear { speech.cancel(); voice.stop() }
        .task(id: scene == .active ? SurfaceLaunch.shared.pending?.id : nil) { await openSurface() }
        .onChange(of: model.session.state) {
            if model.session.state == .connected { Task { await model.getReady() } }
            else if scene != .active { voice.stop() }
        }
    }

    /// Accept only a recent launch for this Mac. A link to a Live Activity
    /// can select a chat but cannot enable the microphone or screen sharing.
    private func openSurface() async {
        let launcher = SurfaceLaunch.shared
        guard scene == .active, let route = launcher.pending else { return }
        defer {
            if launcher.pending?.id == route.id { launcher.pending = nil }
        }
        guard model.mac?.id == route.mac, Date().timeIntervalSince(route.issued) < 12,
              model.pendingPair == nil, !model.isPairing else { return }
        if route.destination == .talk || route.destination == .screen {
            let connected = await model.waitUntilConnected()
            guard !Task.isCancelled, launcher.pending?.id == route.id, scene == .active,
                  model.mac?.id == route.mac, model.pendingPair == nil, !model.isPairing else { return }
            guard connected else { voice.problem = "Your Mac isn’t connected. Check Settings and try again."; return }
        }
        if voice.isOn || speech.isListening {
            if route.destination == .talk { return }
            voice.stop()
            speech.cancel()
        }
        typing = false
        page = .home
        activity = false
        selectedDisplay = nil
        showGuide = false
        showSettings = false
        showChats = false
        showScreen = false
        switch route.destination {
        case .talk:
            guard draft.isEmpty, model.store.activeRequestId == nil else {
                voice.problem = "Finish this draft or task before starting hands-free."
                return
            }
            if model.backend != .mac {
                model.backend = .mac
                model.folder = nil
                model.newChat()
            }
            await voice.start()
        case .screen: showScreen = true
        case .status: showSettings = true
        case .jobs:
            if let id = route.request,
               let chatID = model.store.cards.first(where: { $0.id == id })?.chat,
               let chat = model.store.chats.first(where: { $0.id == chatID }), draft.isEmpty {
                model.open(chat)
            } else { activity = true }
        }
    }

    // MARK: Bars

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("Chats", systemImage: "line.3.horizontal") { showChats = true }.tint(Theme.text).accessibilityIdentifier("chatsButton")
        }
        ToolbarItem(placement: .topBarLeading) {
            Button { showSettings = true } label: {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(model.mac?.name ?? "Mac").font(.headline).lineLimit(1).truncationMode(.middle)
                        Image(systemName: "chevron.down").font(.caption2.bold()).accessibilityHidden(true)
                    }.foregroundStyle(Theme.text)
                    HStack(spacing: 5) {
                        LinkLight(color: stateColor)
                        Text(model.session.state.label).font(.caption).foregroundStyle(Theme.secondary)
                    }
                }
                .frame(maxWidth: 158, alignment: .leading)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("connectionPill")
            .accessibilityHint("Opens Settings, including chat sync and voice preferences.")
        }
        .sharedBackgroundVisibility(.hidden)
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button("Activity", systemImage: "waveform.path.ecg") { activity = true }
                .tint(Theme.text).accessibilityIdentifier("activityButton")
            Button("New chat", systemImage: "square.and.pencil") { withAnimation(reduceMotion ? nil : .snappy) { model.newChat() } }
                .tint(Theme.text)
                .disabled(model.store.messages.isEmpty)
                .accessibilityIdentifier("newChatButton")
        }
    }

    private var stateColor: Color {
        switch model.session.state {
        case .connected: Theme.good
        case .needsSetup: Theme.accent
        case .unreachable: Theme.danger
        }
    }

    private var bottom: some View {
        VStack(spacing: 10) {
            if model.session.state != .connected {
                banner(connectionHelp, button: "Settings") { showSettings = true }
            }
            if elsewhere > 0 {
                Button { showChats = true } label: {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(elsewhere == 1 ? "1 other job running" : "\(elsewhere) other jobs running").font(.footnote.weight(.semibold)).foregroundStyle(Theme.text)
                    }
                    .padding(.horizontal, 16).frame(height: 40).contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .capsule)
                .accessibilityIdentifier("otherJobs")
            }
            if let id = earlierRequest {
                banner("Your Mac is finishing an earlier request.", button: "Stop it") { Task { await model.session.cancel(id) } }
            }
            if let problem = voice.problem ?? speech.problem ?? model.session.status?.problem.flatMap({ model.backend == .mac ? $0 : nil }) ?? idleError {
                banner(problem)
            }
            Composer(draft: $draft, typing: $typing, speech: speech, voice: voice)
        }
        .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 8)
        .frame(maxWidth: 760)
        .animation(reduceMotion ? nil : .snappy, value: speech.isListening)
        .animation(reduceMotion ? nil : .snappy, value: voice.isOn)
    }

    private var connectionHelp: String {
        if model.session.state == .needsSetup { return "Open Tether on your Mac to finish setup." }
        if let seen = model.session.lastSeen {
            return "Mac offline. Last seen " + seen.formatted(date: .abbreviated, time: .shortened) + "."
        }
        return "Check that your Mac is awake and Tether is open."
    }

    /// Jobs running in other chats.
    private var elsewhere: Int { model.store.running.filter { id in !model.store.messages.contains { $0.id == id } }.count }

    private var idleError: String? { model.store.activeRequestId == nil ? model.session.lastError : nil }

    /// The Mac is busy with a request this phone has no message for (e.g. it was deleted).
    private var earlierRequest: UUID? {
        let known = Set(model.store.cards.map(\.id))
        return model.session.status?.runningIds?.first { !known.contains($0) }
    }

    private func banner(_ text: String, button: String? = nil, action: @escaping () -> Void = {}) -> some View {
        HStack(spacing: 12) {
            Text(text).font(.footnote).foregroundStyle(Theme.text).frame(maxWidth: .infinity, alignment: .leading)
            if let button { Button(button, action: action).font(.footnote.weight(.semibold)).tint(Theme.accent) }
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
    }

    private var canStart: Bool {
        draft.isEmpty && !voice.isOn && !speech.isListening && model.session.state == .connected && !model.needsFolder
    }

    @ViewBuilder private var welcome: some View {
        if model.backend != .mac {
            ChatWelcome(backend: model.backend, title: "What should \(model.backend.title) work on?", enabled: canStart) { text in
                Task { await model.send(text) }
            }
        } else {
            let listening = voice.phase == .listening || speech.isListening
            let busy = voice.phase == .starting || voice.phase == .working
            VStack(spacing: shortViewport ? 10 : 16) {
                VStack(spacing: shortViewport ? 8 : 12) {
                    OrbitBadge(working: busy, listening: listening,
                               level: speech.isListening ? speech.level : voice.level)
                        .frame(width: shortViewport ? 80 : 92, height: shortViewport ? 80 : 92).clipShape(.circle)
                        .overlay { Circle().strokeBorder(.white.opacity(0.14)) }
                        .background {
                            SignalHalo(listening: listening, working: busy,
                                       level: speech.isListening ? speech.level : voice.level)
                        }
                        .shadow(color: .black.opacity(0.13), radius: 14, y: 7)
                        .animation(reduceMotion ? nil : .smooth(duration: 0.36), value: listening)
                        .padding(.vertical, shortViewport ? 10 : 18)
                    Text(listening ? "Listening…" : busy ? (voice.phase == .starting ? "Getting ready…" : "Working…") : voice.phase == .speaking ? "Speaking…" : "What should your Mac do?")
                        .font(.system(.title, design: .rounded, weight: .semibold))
                        .multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                        .contentTransition(.opacity)
                }
                .modifier(Arrival(delay: 0))
                if !voice.isOn && !speech.isListening {
                    Button {
                        typing = false
                        Task { await voice.start() }
                    } label: {
                        Label("Talk hands-free", systemImage: "waveform")
                            .font(.headline).foregroundStyle(Theme.onEmber)
                            .frame(maxWidth: .infinity, minHeight: 32)
                    }
                    .buttonStyle(.glassProminent).controlSize(.large).tint(Theme.text)
                    .disabled(!canStart).accessibilityIdentifier("startHandsFree")
                    .modifier(Arrival(delay: 0.045))
                    Toggle(isOn: $speakReplies) {
                        Label("Speak hands-free replies", systemImage: speakReplies ? "speaker.wave.2.fill" : "speaker.slash")
                            .font(.subheadline.weight(.medium)).foregroundStyle(Theme.secondary)
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .padding(.horizontal, 8)
                    .accessibilityIdentifier("homeSpeakReplies")
                    .accessibilityHint("Applies when you start hands-free. Typed requests stay silent.")
                    if !seenGuide {
                        Button("Take a quick tour", systemImage: "book.closed") { showGuide = true }
                            .font(.subheadline.weight(.medium)).buttonStyle(.plain)
                            .frame(minHeight: 44).accessibilityIdentifier("homeGuide")
                    }
                    if draft.isEmpty {
                        suggestions.modifier(Arrival(delay: 0.085))
                        recentChats.modifier(Arrival(delay: 0.12))
                    }
                } else {
                    Text(busy ? "Your Mac is on it." : voice.isOn ? "Try “Open Safari and then open Notes.”" : "Slide up while holding to cancel.")
                        .font(.body).foregroundStyle(Theme.secondary).multilineTextAlignment(.center)
                }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.26), value: voice.phase)
            .animation(reduceMotion ? nil : .smooth(duration: 0.26), value: speech.isListening)
            .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: draft.isEmpty)
        }
    }

    private var suggestions: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 12) {
                suggestion("calendar", "Schedule", "What's on my calendar today?")
                suggestion("doc.text.magnifyingglass", "Finder", "Find the file I edited yesterday")
                suggestion("rectangle.split.2x1", "Workspace", "Put Safari on the left and Notes on the right")
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }

    private func suggestion(_ symbol: String, _ title: String, _ text: String) -> some View {
        Button {
            Task { await model.send(text) }
        } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: symbol).font(.callout.weight(.medium))
                    Text(title).font(.subheadline.weight(.semibold))
                    Spacer()
                    Image(systemName: "arrow.up.right").font(.caption.bold())
                }.foregroundStyle(Theme.secondary)
                Text(text).font(.callout.weight(.medium)).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .containerRelativeFrame(.horizontal) { width, _ in min(260, width * 0.69) }
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .background(Theme.surface.gradient, in: .rect(cornerRadius: 22))
            .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(Theme.text.opacity(0.08)) }
            .contentShape(.rect)
        }
        .buttonStyle(TouchSurface()).disabled(!canStart)
        .scrollTransition(.interactive, axis: .horizontal) { [reduceMotion] content, phase in
            content.scaleEffect(reduceMotion || phase.isIdentity ? 1 : 0.96)
        }
    }

    @ViewBuilder private var recentChats: some View {
        let chats = model.store.listed(in: .inbox, query: "").prefix(2)
        if !chats.isEmpty {
            VStack(spacing: 0) {
                HStack {
                    Text("Continue").font(.headline)
                    Spacer()
                    Button("All chats") { showChats = true }.font(.subheadline)
                }.frame(minHeight: 44)
                ForEach(chats) { chat in
                    Button { model.open(chat) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: chat.backend.symbol).foregroundStyle(Theme.secondary)
                            Text(chat.title).font(.callout.weight(.medium)).lineLimit(1)
                            Spacer(minLength: 4)
                            if chat.isPinned { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(Theme.secondary) }
                            if chat.isRunning { ProgressView().controlSize(.small) }
                            else { Text(chat.date, style: .relative).font(.caption).foregroundStyle(Theme.secondary) }
                        }
                        .frame(minHeight: 46).contentShape(.rect)
                    }
                    .buttonStyle(TouchSurface())
                }
            }.padding(.horizontal, 6)
        }
    }

    // MARK: Conversation

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 28) {
                    if model.store.messages.isEmpty {
                        welcome
                            .padding(.top, shortViewport ? 6 : 20)
                            .frame(maxWidth: 480)
                            .foregroundStyle(Theme.text)
                    }
                    ForEach(model.store.messages) { card in
                        MessageView(card: card, edit: { draft = $0; typing = true }).id(card.id)
                            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 16).padding(.top, 12)
                .frame(maxWidth: 760).frame(maxWidth: .infinity)
            }
            .onGeometryChange(for: Bool.self) { proxy in
                proxy.size.height < 650
            } action: { compact in
                shortViewport = compact
            }
            .scrollEdgeEffectStyle(.soft, for: .all)
            .scrollDismissesKeyboard(.interactively)
            .animation(reduceMotion ? nil : .spring(duration: 0.4), value: model.store.messages.count)
            .onAppear { if !model.store.messages.isEmpty { proxy.scrollTo("bottom") } }
            .onChange(of: model.store.currentChat) { if !model.store.messages.isEmpty { proxy.scrollTo("bottom") } }
            .onChange(of: typing) { if typing { Task { await model.getReady() }; withAnimation { proxy.scrollTo("bottom") } } }
            .onChange(of: model.store.messages) { old, new in
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) {
                    // A new question: show its message from the top, so nothing above Allow is out of view.
                    if let asked = new.last(where: { $0.question != nil }), old.first(where: { $0.id == asked.id })?.question?.id != asked.question?.id {
                        proxy.scrollTo(asked.id, anchor: UnitPoint(x: 0.5, y: 0.05))
                    } else {
                        proxy.scrollTo("bottom")
                    }
                }
            }
        }
    }
}
