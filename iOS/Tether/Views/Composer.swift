import SwiftUI
import RemoteCore
import RemoteClient

/// The message bar: type, or hold the mic and talk. A quick tap on the mic keeps listening until you tap again.
struct Composer: View {
    @Environment(AppModel.self) private var model
    @Binding var draft: String
    var typing: FocusState<Bool>.Binding
    let speech: SpeechService
    let voice: VoiceChat
    @State private var pressedAt: Date?
    @State private var handsFree = false
    @State private var cancelling = false
    @State private var levels: [Double] = Array(repeating: 0, count: 22)
    @Namespace private var glass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var empty: Bool { draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var running: UUID? { model.store.activeRequestId }
    private var ready: Bool { model.session.state == .connected && !model.needsFolder }

    var body: some View {
        Group {
            if voice.isOn {
                talkingPanel.transition(reduceMotion ? .identity : .scale(scale: 0.96, anchor: .bottom).combined(with: .opacity))
            } else { composer.transition(reduceMotion ? .identity : .opacity) }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.26), value: voice.isOn)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.backend != .mac { agentChip }
            GlassEffectContainer(spacing: 8) {
                HStack(alignment: .bottom, spacing: 8) {
                    if speech.isListening { cancelButton } else { plusMenu }
                    HStack(alignment: .bottom, spacing: 4) {
                        field
                        trailing
                    }
                    .padding(4)
                    .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 27))
                    .glassEffectID("field", in: glass)
                    .overlay {
                        RoundedRectangle(cornerRadius: 27)
                            .strokeBorder(cancelling ? Theme.danger : Theme.text.opacity(speech.isListening ? 0.32 : typing.wrappedValue ? 0.16 : 0))
                            .allowsHitTesting(false)
                    }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: typing.wrappedValue)
                    .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: empty)
                }
            }
        }
        .onChange(of: speech.level) { _, l in levels.removeFirst(); levels.append(l) }
        .onChange(of: speech.isListening) { _, on in if !on { handsFree = false; levels = levels.map { _ in 0 } } }
    }

    // MARK: Field

    @ViewBuilder private var field: some View {
        if speech.isListening {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 2) {
                    ForEach(levels.indices, id: \.self) { i in
                        Capsule().fill(Theme.ember).frame(height: 5 + levels[i] * 25).frame(maxWidth: 5)
                    }
                }
                .frame(height: 30).animation(reduceMotion ? nil : .smooth(duration: 0.12), value: levels)
                .accessibilityHidden(true)
                Text(cancelling ? "Let go to cancel" : speech.transcript.isEmpty ? "Listening…" : speech.transcript)
                    .font(.title3.weight(.medium)).foregroundStyle(speech.transcript.isEmpty || cancelling ? Theme.secondary : Theme.text)
                    .lineLimit(5).accessibilityIdentifier("liveTranscript")
            }
            .padding(.horizontal, 16).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            TextField("Ask your Mac", text: $draft, axis: .vertical)
                .font(.body).foregroundStyle(Theme.text).lineLimit(1...6)
                .focused(typing)
                .padding(.horizontal, 16).frame(minHeight: 46)
                .accessibilityIdentifier("askField")
        }
    }

    @ViewBuilder private var trailing: some View {
        if let id = running, empty, !speech.isListening {
            round("stop.fill", label: "Stop") { Haptics.tap(); Task { await model.session.cancel(id) } }.accessibilityIdentifier("stopRequest")
        } else if empty, !speech.isListening, model.backend == .mac {
            HStack(spacing: 4) {
                Button { Task { await voice.start() } } label: {
                    Image(systemName: "waveform").font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.text).frame(width: 46, height: 46).contentShape(.circle)
                }
                .buttonStyle(.plain).disabled(!ready).opacity(ready ? 1 : 0.4)
                .accessibilityLabel("Talk hands-free").accessibilityIdentifier("talkButton")
                .accessibilityHint("Start a conversation and send each request as you finish speaking.")
                mic
            }
        } else if !empty, !speech.isListening {
            round("arrow.up", label: "Send", action: sendDraft)
                .disabled(!ready || running != nil).opacity(ready && running == nil ? 1 : 0.4)
                .accessibilityIdentifier("sendButton")
        } else {
            mic
        }
    }

    private func round(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { disc(symbol) }.buttonStyle(.plain).accessibilityLabel(label)
    }

    private func disc(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 18, weight: .bold)).foregroundStyle(Theme.onEmber)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 46, height: 46).background(Theme.ember, in: .circle)
    }

    // MARK: Mic

    private var mic: some View {
        disc(cancelling ? "xmark" : handsFree ? "arrow.up" : "mic.fill")
            .scaleEffect(pressedAt != nil && !reduceMotion ? 1.08 + speech.level * 0.1 : 1)
            .shadow(color: Theme.emberSolid.opacity(speech.isListening ? 0.7 : 0), radius: 14)
            .opacity(ready ? 1 : 0.4)
            .animation(reduceMotion ? nil : .snappy, value: pressedAt)
            .contentShape(.circle)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        guard ready else { return }
                        if pressedAt == nil {
                            pressedAt = Date()
                            Haptics.press()
                            Task { await model.getReady() }
                            if !handsFree { Task { await speech.start() } }
                        }
                        cancelling = v.translation.height < -70
                    }
                    .onEnded { _ in
                        guard let start = pressedAt else { return }
                        pressedAt = nil
                        defer { cancelling = false }
                        if cancelling { cancel() }
                        else if !handsFree, Date().timeIntervalSince(start) < 0.35 { handsFree = true }   // a tap: keep listening
                        else { finish() }
                    }
            )
            .accessibilityElement()
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(speech.isListening ? "Send what you said" : "Talk to your Mac")
            .accessibilityAction { if speech.isListening { finish() } else if ready { handsFree = true; Task { await speech.start() } } }
            .accessibilityIdentifier("micOrb")
            .accessibilityHint("Hold and release for a single request, or tap once to record and again to send.")
    }

    private var cancelButton: some View {
        Button(action: cancel) {
            Image(systemName: "xmark").font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.text).frame(width: 54, height: 54)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .glassEffectID("side", in: glass)
        .accessibilityLabel("Cancel")
    }

    private func finish() {
        Haptics.release()
        handsFree = false
        Task {
            let said = await speech.finish()
            guard !VoiceWords.hasWords(said) else { await model.send(said); return }
            let missed = "Didn't catch that. Hold the mic and try again."
            speech.problem = missed
            Haptics.warning()
            try? await Task.sleep(for: .seconds(3))
            if speech.problem == missed { speech.problem = nil }
        }
    }

    private func cancel() {
        speech.cancel()
        handsFree = false
        Haptics.warning()
    }

    private func sendDraft() {
        let text = draft
        draft = ""
        typing.wrappedValue = false      // make room for the reply
        Task { await model.send(text) }
    }

    // MARK: Talking hands-free

    private var talkingPanel: some View {
        HStack(spacing: 14) {
            Button { voice.stop() } label: {
                Image(systemName: "xmark").font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.text).frame(width: 54, height: 54).contentShape(.circle)
            }
            .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel("Stop talking").accessibilityIdentifier("endTalk")
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(talkTitle)
                    if voice.quiet {
                        Image(systemName: "speaker.slash").accessibilityLabel("Silent replies")
                    }
                }
                .font(.footnote.weight(.semibold)).foregroundStyle(Theme.accent)
                if let first = voice.pending.first, voice.promptID == nil {
                    Text("Next · " + first).font(.caption).foregroundStyle(Theme.secondary).lineLimit(1)
                }
                Text(voice.heard.isEmpty ? talkHint : voice.heard).font(.body.weight(.medium))
                    .foregroundStyle(voice.heard.isEmpty ? Theme.secondary : Theme.text).lineLimit(4).contentTransition(.opacity)
                    .accessibilityIdentifier("talkTranscript")
                    .task(id: voice.promptID) { if let id = voice.promptID { voice.promptDisplayed(id) } }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            OrbitBadge(working: voice.phase == .working || voice.phase == .starting,
                       listening: voice.phase == .listening, level: voice.level)
                .frame(width: 38, height: 38).clipShape(.rect(cornerRadius: 9))
        }
        .padding(.leading, 4).padding(.trailing, 20).padding(.vertical, 8)
        .glassEffect(.regular, in: .rect(cornerRadius: 34))
    }

    private var talkTitle: String {
        if voice.promptID != nil { return "Waiting for your answer" }
        if !voice.pending.isEmpty { return "\(voice.pending.count) queued" }
        return switch voice.phase {
        case .starting: "Starting"
        case .listening: "Listening"
        case .working: "Your Mac is on it"
        case .speaking: "Speaking"
        case .off: ""
        }
    }

    private var talkHint: String {
        if voice.quiet, !voice.prompt.isEmpty { return voice.prompt }
        return switch voice.phase {
        case .starting: "Getting the microphone ready…"
        case .speaking: "Talk over it to interrupt."
        case .working: "Say “stop” to stop it."
        default: "Say what you need. Say “that's all” when you're done."
        }
    }

    // MARK: Who does the work

    private var plusMenu: some View {
        Menu {
            Section("Who should do it") {
                ForEach(Backend.allCases, id: \.self) { b in
                    Button { model.backend = b; if b == .mac { model.folder = nil } } label: {
                        Label(b.title, systemImage: model.backend == b ? "checkmark" : b.symbol)
                    }
                    .disabled(!model.availableBackends.contains(b))
                }
            }
            if model.backend != .mac { Section("Folder on your Mac") { folders } }
        } label: {
            Image(systemName: "plus").font(.system(size: 20, weight: .medium)).foregroundStyle(Theme.text).frame(width: 54, height: 54)
                .contentShape(.circle)
        }
        .glassEffect(.regular.interactive(), in: .circle)
        .glassEffectID("side", in: glass)
        .accessibilityLabel("Options")
        .accessibilityIdentifier("backendPicker")
    }

    @ViewBuilder private var folders: some View {
        if model.folders.isEmpty { Text("None allowed yet. Add one from Tether's menu on your Mac.") }
        ForEach(model.folders, id: \.self) { f in
            Button { model.folder = f } label: { Label((f as NSString).lastPathComponent, systemImage: model.folder == f ? "checkmark" : "folder") }
        }
    }

    private var agentChip: some View {
        HStack(spacing: 8) {
            Label(model.backend.title, systemImage: model.backend.symbol).font(.footnote.weight(.semibold)).foregroundStyle(Theme.text)
            Menu { folders } label: {
                Text(model.folder.map { ($0 as NSString).lastPathComponent } ?? "Choose a folder").font(.footnote.weight(.medium)).foregroundStyle(Theme.accent)
            }
            Button { model.backend = .mac; model.folder = nil } label: {
                Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(Theme.secondary).frame(width: 30, height: 30)
            }
            .accessibilityLabel("Go back to your Mac")
        }
        .padding(.leading, 16).padding(.trailing, 5).frame(height: 40)
        .glassEffect(.regular, in: .capsule)
    }
}
