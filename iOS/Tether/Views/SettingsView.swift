import RemoteClient
import SwiftUI
import RemoteCore

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage(BackgroundVoice.preference) private var backgroundVoice = false
    @AppStorage("speakReplies") private var speakReplies = false
    @State private var confirmUnpair = false
    @State private var confirmClear = false
    @State private var showGuide = false

    var body: some View {
        NavigationStack {
            List {
                connection
                Section("Assistant") {
                    Toggle("Speak Replies", systemImage: "speaker.wave.2", isOn: $speakReplies)
                        .accessibilityIdentifier("settingsSpeakReplies")
                    Text("Applies the next time you start hands-free with Tether open. Typed requests, holding the mic and background listening stay silent.")
                        .font(.footnote).foregroundStyle(.secondary)
                    NavigationLink {
                        Form {
                            Section {
                                Toggle("Keep listening in background", isOn: $backgroundVoice)
                            } footer: {
                                Text("Start hands-free in Tether first. When you leave, the microphone stays on for up to 15 minutes, even while locked. Anyone nearby can say “Hey Tether, open Notes”. Say “stop listening” to end. Approvals require reopening Tether.")
                            }
                            VoiceSettings()
                        }.navigationTitle("Voice & language")
                    } label: { Label("Voice & language", systemImage: "waveform") }
                    if let s = model.session.status, let brains = s.brains, let now = s.brain {
                        Picker("Brain", selection: Binding(get: { now }, set: { b in
                            Haptics.tap()
                            Task { await model.session.send(.setBrain(b)) }
                        })) {
                            ForEach(brains, id: \.self) { b in
                                Text(b == .other ? s.otherName ?? b.title : b.title).tag(b)
                            }
                        }
                        .accessibilityIdentifier("brainPicker")
                    }
                    NavigationLink { JobAlertSettings() } label: { Label("Notifications", systemImage: "bell") }
                    NavigationLink { MemoryView() } label: { Label("Memory", systemImage: "brain") }
                        .accessibilityIdentifier("memoryLink")
                    NavigationLink { UsageView() } label: { Label("Usage", systemImage: "chart.bar") }
                        .accessibilityIdentifier("usageLink")
                }
                pairedMacs
                Section {
                    Button("Delete chats for this Mac", role: .destructive) { confirmClear = true }
                        .disabled(model.store.cards.isEmpty || !model.canSwitch)
                    Button("Unpair this Mac", role: .destructive) { confirmUnpair = true }.disabled(!model.canSwitch)
                } header: { Text("On this iPhone") } footer: {
                    Text("Speech recognition runs on this iPhone. Tether encrypts the connection to your Mac. Your Mac may send request content to the AI provider you choose.")
                }
            }
            .scrollContentBackground(.hidden)
            .background { Backdrop() }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(isPresented: $showGuide) { TetherGuide() }
            .confirmationDialog("Delete local chats?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Delete from this iPhone", role: .destructive) {
                    guard model.canSwitch else { return }
                    model.store.clear()
                    model.newChat()
                }
            } message: {
                Text("This clears the saved chats for this Mac on this iPhone. The Mac keeps its copies.")
            }
            .confirmationDialog("Unpair \(model.mac?.name ?? "this Mac")?", isPresented: $confirmUnpair, titleVisibility: .visible) {
                Button("Unpair", role: .destructive) { model.unpair(); dismiss() }
            } message: {
                Text("This removes its saved chats from this phone. To use it again scan a new pairing code. To stop this iPhone completely, also revoke it in the Mac’s Tether menu.")
            }
        }
    }

    private var connection: some View {
        Section {
            HStack(spacing: 14) {
                Image(systemName: "macbook").font(.title2)
                    .frame(width: 46, height: 46).background(Theme.raised, in: .rect(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.mac?.name ?? "Mac").font(.headline)
                    HStack(spacing: 5) {
                        LinkLight(color: model.session.state == .connected ? Theme.good : Theme.danger)
                        Text(model.session.state.label).font(.subheadline)
                    }
                    if let mac = model.mac {
                        Text("\(mac.host):\(String(mac.port))").font(Theme.code).foregroundStyle(Theme.secondary)
                    }
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            if model.session.state == .unreachable, let mac = model.mac {
                if let seen = model.session.lastSeen {
                    LabeledContent("Last online", value: seen.formatted(date: .abbreviated, time: .shortened))
                }
                Button("Reconnect now", systemImage: "arrow.clockwise") { model.session.connect(to: mac) }
                    .disabled(model.isPairing)
            }
            NavigationLink {
                List {
                    Section {
                        LabeledContent("Sync chat history", value: syncState)
                    } footer: {
                        Text("Your Mac controls which phones receive its chat history. Open Tether on your Mac to change this setting.")
                    }
                    Section("On your Mac") {
                        Label("Open Tether and select Settings", systemImage: "1.circle")
                        Label("Phones & Folders", systemImage: "2.circle")
                        Label("Turn on Sync chat history beside this iPhone", systemImage: "3.circle")
                    }
                    Section("On this iPhone") {
                        Text("Return to Chats while connected to see recent conversations. Each paired Mac has a separate history.")
                    }
                }
                .navigationTitle("Chat history")
            } label: {
                LabeledContent("Sync chat history", value: syncState)
            }
            .accessibilityIdentifier("historySyncHelp")
            Button("Quick tour", systemImage: "book.closed") { showGuide = true }
                .accessibilityIdentifier("settingsGuide")
        }
    }

    private var syncState: String {
        guard model.session.state == .connected else { return "Offline" }
        guard let enabled = model.session.historySyncEnabled else { return "Check Mac" }
        return enabled ? "On" : "Off"
    }

    private var pairedMacs: some View {
        Section {
            ForEach(model.macs.macs) { mac in
                Button {
                    model.select(mac)
                    dismiss()
                } label: {
                    HStack {
                        Image(systemName: "desktopcomputer")
                        VStack(alignment: .leading) {
                            Text(mac.name)
                            Text(mac.host + " · " + PairingCheck.fingerprint(mac.id))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if mac.id == model.mac?.id { Image(systemName: "checkmark") }
                    }
                }
                .disabled(!model.canSwitch || model.mac?.id == mac.id)
            }
            Button("Pair another Mac", systemImage: "plus") {
                model.pairingError = nil
                dismiss()
                model.addingMac = true
            }.disabled(!model.canSwitch)
        } header: {
            Text("Paired Macs")
        } footer: {
            Text(model.canSwitch ? "Switching restores the last open conversation on this Mac. In Shortcuts, set Mac name on Ask My Mac to choose a specific computer." : "Finish any jobs, voice session, screen sharing or draft before switching Macs.")
        }
    }
}

/// Nonblocking by design. Only presents when requested and never opens the mic.
struct TetherGuide: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("didSeePhoneTour") private var seen = false
    @State private var page = 0

    private struct Page {
        let title: String
        let symbol: String
        let detail: String
        let hint: String
    }

    private let pages = [
        Page(title: "Talk hands-free", symbol: "waveform",
             detail: "On Home, choose whether to hear replies and tap Talk hands-free. Allow microphone and speech access, then say “Open Notes and then open Safari.”",
             hint: "Say “that’s all” to finish. Hold the mic for just one request. Replies appear silently unless you turn on Speak Replies."),
        Page(title: "See your Mac", symbol: "macbook",
             detail: "Open Screen and choose your Mac display. Start in view-only mode and turn on control when you need it.",
             hint: "With Your Mac selected, tap the viewfinder, drag a box over the area you want to discuss, then tap Ask."),
        Page(title: "Choose an agent", symbol: "plus",
             detail: "Tap plus beside the message field to choose Your Mac, Claude Code or Codex. Coding agents need an allowed project folder.",
             hint: "Open Agents to check coding jobs. Review requests for permission before allowing them."),
        Page(title: "Share a folder", symbol: "folder",
             detail: "In Tether on your Mac, go to Settings → Phones & Folders and expand Files, clipboard & automations for your iPhone. Choose a folder, then open Files on your phone.",
             hint: "Uploads, clipboard text and automation controls each have their own switch. Only enable what you need."),
        Page(title: "Find your conversations", symbol: "line.3.horizontal",
             detail: "Tap the menu at the top left to search chats. Tap your Mac’s name next to it to see connection details and sync status.",
             hint: "For Mac chats on your phone, open Tether on your Mac. In Settings → Phones & Folders, turn on Sync chat history for this iPhone.")
    ]

    var body: some View {
        let item = pages[page]
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    Image(systemName: item.symbol).font(.system(size: 34, weight: .medium))
                        .foregroundStyle(Theme.onEmber).frame(width: 80, height: 80)
                        .background(Theme.text, in: .rect(cornerRadius: 24))
                        .accessibilityHidden(true)
                    Text(item.title).font(.title.bold()).accessibilityAddTraits(.isHeader)
                    Text(item.detail).font(.body)
                    Text(item.hint).font(.callout).foregroundStyle(Theme.secondary)
                }
                .frame(maxWidth: 440)
                .multilineTextAlignment(.center).padding(26)
                .id(page)
            }
            .defaultScrollAnchor(.center, for: .alignment)
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 16) {
                    if page > 0 { Button("Back") { change(-1) }.buttonStyle(.glass) }
                    Button {
                        if page == pages.count - 1 { dismiss() } else { change(1) }
                    } label: {
                        Text(page == pages.count - 1 ? "Done" : "Next")
                            .font(.headline).foregroundStyle(Theme.onEmber).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent).tint(Theme.text)
                    .accessibilityIdentifier("guideNext")
                }
                .controlSize(.large).frame(maxWidth: 440).padding(20)
            }
            .background { Backdrop() }
            .navigationTitle("Quick tour · \(page + 1) of \(pages.count)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                        .accessibilityIdentifier("guideClose")
                }
            }
        }
        .presentationDetents([.large])
        .onAppear { seen = true }
    }

    private func change(_ delta: Int) {
        withAnimation(reduceMotion ? nil : .smooth) {
            page = min(pages.count - 1, max(0, page + delta))
        }
    }
}
