import AppKit
import AVFoundation
import Carbon.HIToolbox
import Speech
import SwiftUI
import RemoteClient
import MacTools

/// Sound and speech results arrive on background threads. A callback written inside a main-thread class is tied to the
/// main thread unless it's made here, and Swift stops the app when such a callback runs anywhere else.
enum Mic {
    nonisolated static func tap(_ hear: @escaping @Sendable (AVAudioPCMBuffer) -> Void) -> AVAudioNodeTapBlock { { b, _ in hear(b) } }
    nonisolated static func words(_ got: @escaping @Sendable (String) -> Void) -> (SFSpeechRecognitionResult?, (any Error)?) -> Void {
        { result, _ in if let t = result?.bestTranscription.formattedString { got(t) } }
    }
}

/// Hold ⌃⌥T anywhere, speak, let go: Tether hears it on this Mac and does it. A small bubble shows what's happening.
@MainActor @Observable
final class MacVoice {
    var transcript = ""
    var listening = false
    var problem: String?
    /// Where the problem gets fixed, opened by tapping the bubble.
    @ObservationIgnored var fix: URL?
    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    /// Apple's newer recognizer, when this Mac has it: quicker, and it never cuts off the last word.
    @ObservationIgnored private var ears: Ears?
    @ObservationIgnored private var hotKey: EventHotKeyRef?
    @ObservationIgnored var onSpoken: ((String) -> Void)?
    /// The shortcut went down.
    @ObservationIgnored var onStart: (() -> Void)?
    /// A quick tap rather than a hold: hands-free talking, on or off.
    @ObservationIgnored var onTap: (() -> Void)?
    /// True while hands-free talking is on: the shortcut then only turns it off.
    @ObservationIgnored var talking: () -> Bool = { false }
    @ObservationIgnored private var pressedAt = Date.distantPast
    @ObservationIgnored private var tapOnly = false
    /// The shortcut is down. Recording happens only while it is.
    @ObservationIgnored private var held = false
    @ObservationIgnored private var press = 0
    static let longest: Double = 60

    static let shortcut = "⌃⌥T"

    func installHotKey() {
        var types = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, data in
            guard let event, let data else { return noErr }
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            let voice = Unmanaged<MacVoice>.fromOpaque(data).takeUnretainedValue()
            MainActor.assumeIsolated { pressed ? voice.down() : voice.up() }
            return noErr
        }, 2, &types, me, nil)
        RegisterEventHotKey(UInt32(kVK_ANSI_T), UInt32(controlKey | optionKey), EventHotKeyID(signature: OSType(0x5445_5448), id: 1), GetApplicationEventTarget(), 0, &hotKey)
    }

    var suspended = false {
        didSet { if suspended { cancelHold(); VoicePanel.shared.hide(after: 0) } }
    }

    private func down() {
        guard !suspended else { return }
        pressedAt = Date()
        tapOnly = talking()
        if tapOnly { onTap?() } else { start() }
    }

    private func up() {
        guard !suspended else { return }
        if tapOnly { tapOnly = false; return }
        // A quick tap: not a held request, so nothing is sent. It turns hands-free talking on instead.
        if Date().timeIntervalSince(pressedAt) < 0.35 { cancelHold(); onTap?() } else { finish() }
    }

    private func cancelHold() {
        held = false; press += 1
        if listening { listening = false; engine.stop(); engine.inputNode.removeTap(onBus: 0) }
        request?.endAudio(); task?.cancel(); task = nil; request = nil
        ears?.close(); ears = nil
        transcript = ""
    }

    func start() {
        guard !suspended, !held, !listening else { return }
        held = true
        press += 1
        let mine = press
        problem = nil; fix = nil; transcript = ""
        VoicePanel.shared.show(self)
        onStart?()
        Task { [weak self] in
            let allowed = await Self.allowed()
            guard let self else { return }
            guard held, press == mine else { return }           // let go while macOS was asking
            guard allowed else {
                problem = "Allow the microphone and speech recognition for Tether. Click here to open the setting."
                let pane = SFSpeechRecognizer.authorizationStatus() == .authorized ? "Privacy_Microphone" : "Privacy_SpeechRecognition"
                fix = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")
                return
            }
            let language = VoiceLanguage.selected
            let hints = VoiceWords.vocabulary(apps: language.hints + Array(Apps.installed().keys))
            if await Ears.isReady(language.locale), let e = await Ears(language.locale, expecting: hints, onText: { [weak self] t in Task { @MainActor in self?.transcript = t } }) {
                guard held, press == mine else { e.close(); return }
                ears = e
                let input = engine.inputNode
                input.removeTap(onBus: 0)
                input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0), block: Mic.tap { b in e.hear(b) })
                do { engine.prepare(); try engine.start() } catch { problem = "The microphone couldn't start."; e.close(); ears = nil; return }
                listening = true
                Task { try? await Task.sleep(for: .seconds(Self.longest)); if press == mine { finish() } }
                return
            }
            guard held, press == mine else { return }
            guard let recognizer = SFSpeechRecognizer(locale: language.locale), recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else { problem = "Speech recognition isn't available right now."; return }
            let r = SFSpeechAudioBufferRecognitionRequest()
            r.shouldReportPartialResults = true
            r.requiresOnDeviceRecognition = true
            r.contextualStrings = Array(hints.prefix(100))
            request = r
            let input = engine.inputNode
            input.removeTap(onBus: 0)
            nonisolated(unsafe) let sink = r            // only ever appended to, from the audio thread
            input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0), block: Mic.tap { b in sink.append(b) })
            guard held, press == mine else { return }
            do { engine.prepare(); try engine.start() } catch { problem = "The microphone couldn't start."; return }
            listening = true
            Task { try? await Task.sleep(for: .seconds(Self.longest)); if press == mine { finish() } }
            task = recognizer.recognitionTask(with: r, resultHandler: Mic.words { [weak self] text in Task { @MainActor in self?.transcript = text } })
        }
    }

    func finish() {
        held = false
        guard listening else { if problem == nil { VoicePanel.shared.hide(after: 0.5) }; return }
        listening = false
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        let e = ears
        ears = nil
        let mine = press
        Task {
            if let e {
                let result = await e.finish()
                guard mine == press, !suspended else { return }
                transcript = result
            } else {
                try? await Task.sleep(for: .milliseconds(500))       // the last words
                guard mine == press, !suspended else { return }
                task?.cancel(); task = nil; request = nil
            }
            let said = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            if VoiceWords.hasWords(said) { onSpoken?(VoiceWords.localCommand(said)); return }
            problem = "Didn't catch that. Hold \(Self.shortcut), speak, then let go."
            VoicePanel.shared.hide(after: 2.5)
        }
    }

    /// macOS answers on a background thread, so this mustn't be tied to the main one: that stopped Tether the moment the shortcut was used.
    nonisolated static func allowed() async -> Bool {
        let speech = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            SFSpeechRecognizer.requestAuthorization { @Sendable status in c.resume(returning: status == .authorized) }
        }
        return speech ? await AVCaptureDevice.requestAccess(for: .audio) : false
    }
}

/// The small bubble at the top of the screen.
@MainActor
final class VoicePanel {
    static let shared = VoicePanel()
    private var panel: NSPanel?
    private var hiding: Task<Void, Never>?
    var onOpen: (() -> Void)?

    func show(_ voice: MacVoice, model: MacModel? = nil, request: UUID? = nil) {
        hiding?.cancel()
        let p = panel ?? NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 120), styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        p.level = .statusBar; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.contentView = NSHostingView(rootView: VoiceBubble(voice: voice, model: model, request: request, open: { [weak self] in
            if let f = voice.fix { NSWorkspace.shared.open(f) } else { self?.onOpen?() }
            self?.hide(after: 0)
        }))
        if let screen = NSScreen.main {
            p.setFrame(NSRect(x: screen.frame.midX - 230, y: screen.visibleFrame.maxY - 150, width: 460, height: 140), display: true)
        }
        panel = p
        p.orderFrontRegardless()
    }

    func showTalk(_ talk: MacTalk) {
        hiding?.cancel()
        let p = panel ?? NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 120), styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        p.level = .statusBar; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.contentView = NSHostingView(rootView: TalkBubble(talk: talk))
        if let screen = NSScreen.main { p.setFrame(NSRect(x: screen.frame.midX - 230, y: screen.visibleFrame.maxY - 150, width: 460, height: 140), display: true) }
        panel = p
        p.orderFrontRegardless()
    }

    func hide(after seconds: Double) {
        hiding?.cancel()
        hiding = Task { try? await Task.sleep(for: .seconds(seconds)); if !Task.isCancelled { panel?.orderOut(nil) } }
    }
}

struct VoiceBubble: View {
    let voice: MacVoice
    let model: MacModel?
    let request: UUID?
    let open: () -> Void

    private var card: RequestCard? { request.flatMap { id in model?.store.cards.first { $0.id == id } } }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            OrbitBadge(working: card?.isRunning == true && card?.question == nil)
                .frame(width: 36, height: 36).clipShape(.rect(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 6) {
                if let p = voice.problem { Text(p).foregroundStyle(.secondary) }
                else if let card {
                    Text(card.text).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    if let q = card.question {
                        Text(q.text).font(.body.weight(.semibold))
                        Text("Answer in Tether's window.").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(card.answer ?? card.steps.last ?? "Working…").font(.body).lineLimit(4)
                    }
                } else {
                    Text(voice.transcript.isEmpty ? "Listening…" : voice.transcript).font(.title3.weight(.medium)).lineLimit(3)
                    Text("Let go of \(MacVoice.shortcut) to send").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .frame(width: 440, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 26))
        .contentShape(.rect)
        .onTapGesture(perform: open)
        .padding(10)
    }
}
