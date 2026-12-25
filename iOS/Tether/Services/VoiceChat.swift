@preconcurrency import AVFoundation
import SwiftUI
import Speech
import RemoteCore
import RemoteClient

/// Talking with your Mac hands-free: it listens, works out when you've finished, answers out loud, and stops when you talk over it.
/// Everything you say is turned into text on this iPhone; only the text goes to the Mac.
@MainActor @Observable
final class VoiceChat {
    enum Phase: Equatable { case off, starting, listening, working, speaking }
    private(set) var phase = Phase.off
    private(set) var heard = ""
    private(set) var level = 0.0
    var problem: String?
    private(set) var quiet = true
    private(set) var prompt = ""
    private(set) var promptID: UUID?
    private var newFlow: TalkFlow { quiet ? .overlay : .handsFreePhone }

    private var inBackground = false
    @ObservationIgnored private var deadline: Task<Void, Never>?

    func visibilityChanged(active: Bool) {
        guard isOn, inBackground == active else { return }
        if !active {
            guard phase != .starting, !flow.awaitingAnswer, model.backend == .mac, model.session.state == .connected,
                  UserDefaults.standard.bool(forKey: BackgroundVoice.preference) else { stop(); return }
            if !quiet { hush() }
            deadline = Task { [weak self] in
                do { try await Task.sleep(for: BackgroundVoice.duration) } catch { return }
                self?.stop()
            }
        } else {
            deadline?.cancel()
        }
        inBackground = !active
        // Never dispatch an utterance captured on the other side of a lock/unlock.
        turn += 1
        ears?.nextTurn(); detector.reset(); heard = ""
        lastHeard = Date()
    }

    func promptDisplayed(_ id: UUID) {
        guard !inBackground, phase != .off, promptID == id, flow.awaitingAnswer else { return }
        turn += 1
        ears?.nextTurn(); detector.reset(); heard = ""
        flow.listening()
    }

    @ObservationIgnored private let model: AppModel
    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private let player = AVAudioPlayerNode()
    @ObservationIgnored private let mouth = Mouth()
    @ObservationIgnored private var ears: Ears?
    @ObservationIgnored private var detector = TurnDetector()
    var pending: [String] { flow.pending }
    private var flow = TalkFlow.handsFreePhone
    @ObservationIgnored private var started = Date()
    @ObservationIgnored private var lastHeard = Date()
    @ObservationIgnored private var queue: [String] = []
    @ObservationIgnored private var saying: String?
    @ObservationIgnored private var talking: Task<Void, Never>?
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var ending = false
    @ObservationIgnored private var interruption: NSObjectProtocol?
    /// Goes quiet by itself after this long with nothing said and nothing happening.
    static let patience: TimeInterval = 30

    init(model: AppModel) { self.model = model }

    var isOn: Bool { phase != .off }

    func start() async {
        guard phase == .off, UIApplication.shared.applicationState == .active else { return }
        quiet = !UserDefaults.standard.bool(forKey: "speakReplies")
        prompt = ""; promptID = nil
        phase = .starting; problem = nil; heard = ""
        guard await Permission.ask() else { problem = Permission.problem; phase = .off; return }
        let language = VoiceLanguage.selected
        if !(await Ears.isReady(language.locale)) {
            heard = "Getting the voice ready…"
            guard await Ears.install(language.locale) else { problem = "Talking hands-free needs Apple's newer speech recognition, which isn't available for your language on this iPhone. Hold the mic instead."; phase = .off; heard = ""; return }
        }
        guard phase == .starting else { return }          // ended while getting ready
        heard = ""
        let rules = VoiceRules(UserDefaults.standard.string(forKey: VoiceRules.key) ?? "")
        ears = await Ears(language.locale, expecting: VoiceWords.vocabulary(apps: language.hints + rules.vocabulary)) { [weak self] t in Task { @MainActor in self?.understood(t) } }
        guard phase == .starting else { ears?.close(); ears = nil; return }
        guard let ears else { problem = "Couldn't start listening. Hold the mic instead."; phase = .off; return }
        do {
            let s = AVAudioSession.sharedInstance()
            if quiet {
                try s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP, .mixWithOthers])
            } else {
                try s.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP, .duckOthers])
            }
            try s.setActive(true)
            // The iPhone's own echo cancelling takes what's played through this engine back out of the microphone.
            if !quiet {
                try engine.inputNode.setVoiceProcessingEnabled(true)
                if !engine.attachedNodes.contains(player) { engine.attach(player) }
                engine.connect(player, to: engine.mainMixerNode, format: Mouth.format)
            }
            let input = engine.inputNode
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { [weak self] b, _ in
                ears.hear(b)
                let db = Ears.level(b)
                Task { @MainActor in self?.sound(db) }
            }
            engine.prepare()
            try engine.start()
            if !quiet { player.play() }
        } catch {
            problem = "Couldn't start the microphone."
            stop(); return
        }
        interruption = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.stop() }
        }
        UIApplication.shared.isIdleTimerDisabled = true
        started = Date(); lastHeard = Date(); detector = TurnDetector(); flow = newFlow
        flow.rules = rules
        phase = .listening
        Haptics.press()
        await model.getReady()
        if !quiet { await mouth.warmUp() }
    }

    func stop() {
        guard phase != .off else { return }
        deadline?.cancel(); deadline = nil; inBackground = false
        turn += 1; flow.interrupted()
        talking?.cancel(); talking = nil; queue = []; saying = nil
        if !quiet { mouth.stop(); player.stop() }
        engine.inputNode.removeTap(onBus: 0)
        if engine.isRunning { engine.stop() }
        try? engine.inputNode.setVoiceProcessingEnabled(false)
        ears?.close(); ears = nil
        if let interruption { NotificationCenter.default.removeObserver(interruption) }
        interruption = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        UIApplication.shared.isIdleTimerDisabled = false
        phase = .off; heard = ""; level = 0; flow = newFlow; promptID = nil; prompt = ""
        Haptics.release()
    }

    // MARK: Hearing

    private var now: Double { Date().timeIntervalSince(started) }

    private func sound(_ db: Double) {
        guard phase != .off, phase != .starting else { return }
        level = max(0, min(1, (db + 55) / 40))
        switch detector.hear(level: db, at: now) {
        case .none: break
        case .settle: Task { if let t = await ears?.settle() { detector.understood(t, complete: flow.rules.resolve(t) != t) } }
        case .end: Task { await endOfTurn() }
        }
        if !inBackground, phase == .listening, !flow.isWorking, Date().timeIntervalSince(lastHeard) > Self.patience { stop() }
    }

    private func understood(_ t: String) {
        guard phase != .off else { return }
        detector.understood(t, complete: flow.rules.resolve(t) != t)
        if let s = saying, phase == .speaking {
            // Talking over it: what's said is theirs only if it isn't Tether's own voice coming back.
            guard !VoiceWords.isEcho(t, of: s + " " + queue.joined(separator: " ")), VoiceWords.words(t).count >= 2 || VoiceWords.isStop(t) else { return }
            hush()
        }
        heard = t
        lastHeard = Date()
    }

    private func endOfTurn() async {
        guard !ending, let ears, phase != .speaking else { return }
        ending = true
        defer { ending = false }
        let startedTurn = turn
        let said = await ears.settle()
        guard startedTurn == turn, phase != .speaking, phase != .off else { return }
        ears.nextTurn(); detector.reset(); heard = ""
        guard !said.isEmpty else { return }
        lastHeard = Date()
        if inBackground {
            guard !flow.awaitingAnswer else { stop(); return }
            guard let command = BackgroundVoice.command(said) else { return }
            if VoiceWords.isGoodbye(command) { stop(); return }
            await act(flow.heard(command))
        } else if UIApplication.shared.applicationState == .active {
            await act(flow.heard(said))
        }
    }

    // MARK: Doing

    private func act(_ effects: [TalkFlow.Effect]) async {
        for e in effects {
            guard isOn else { return }
            if inBackground || UIApplication.shared.applicationState != .active {
                if flow.awaitingAnswer { stop(); return }
                switch e {
                case .answer, .saveRule: stop(); return
                default: break
                }
            }
            switch e {
            case .saveRule(let rule): flow.rules = VoiceRules.save(rule)
            case .send(let text):
                phase = .working; prompt = ""; promptID = nil
                Haptics.tap()
                let sessionStart = started
                let request = await model.sendForId(text)
                guard phase != .off, started == sessionStart else { return }
                if let id = request {
                    await act(flow.sent(id))
                    if let card = model.store.cards.first(where: { $0.id == id }) { await act(flow.update(card)) }
                } else {
                    let rules = flow.rules
                    flow = newFlow
                    flow.rules = rules
                    say("Your Mac isn't connected.")
                }
            case .cancel(let id): await model.session.cancel(id)
            case .answer(let id, let q, let v): await model.session.answer(id, questionId: q, value: v)
            case .say(let s): say(s)
            case .hush:
                if quiet { promptID = nil; prompt = ""; heard = "" }
                else { hush() }
            case .end: stop(); return
            }
        }
    }

    /// The Mac sent something about the request being talked about.
    func cardChanged(_ c: RequestCard) {
        guard phase != .off else { return }
        Task {
            guard phase != .off else { return }
            let effects = flow.update(c)
            if promptID != nil, !flow.awaitingAnswer {
                promptID = nil; prompt = ""
                if flow.isWorking { phase = .working }
            }
            await act(effects)
            if isOn, !flow.isWorking, queue.isEmpty, saying == nil { phase = .listening }
        }
    }

    // MARK: Speaking

    private func say(_ s: String) {
        guard phase != .off else { return }
        if inBackground || quiet {
            lastHeard = Date()
            prompt = s
            promptID = flow.awaitingAnswer ? UUID() : nil
            phase = flow.isWorking && !flow.awaitingAnswer ? .working : .listening
            return
        }
        // Discard any in-flight recognition from before this prompt.
        turn += 1
        queue.append(s)
        guard talking == nil else { return }
        talking = Task { [weak self] in
            var playedAll = true
            while let self, !Task.isCancelled, !self.queue.isEmpty {
                let line = self.queue.removeFirst()
                self.saying = line
                self.phase = .speaking
                self.ears?.nextTurn(); self.detector.reset()
                if !(await self.play(line)) { playedAll = false }
                // Leave the speaker tail in the old recognition turn.
                if self.flow.awaitingAnswer, self.queue.isEmpty {
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
            guard let self, !Task.isCancelled, self.phase != .off else { return }
            self.saying = nil; self.talking = nil
            if playedAll { self.flow.listening() } else { self.flow.interrupted() }
            self.phase = self.flow.awaitingAnswer || !self.flow.isWorking ? .listening : .working
            self.ears?.nextTurn(); self.detector.reset(); self.lastHeard = Date()
        }
    }

    // Queue speech without a gap. Only the end marker below waits for playback.
    private func enqueue(_ buffer: AVAudioPCMBuffer) {
        player.scheduleBuffer(buffer, completionHandler: nil)
    }

    private func play(_ line: String) async -> Bool {
        var last: AVAudioPCMBuffer?
        for await b in mouth.say(line) {
            guard !Task.isCancelled else { return false }
            enqueue(b)
            last = b
        }
        guard let last, !Task.isCancelled else { return false }
        // Until the last of it has actually been heard.
        let end = AVAudioPCMBuffer(pcmFormat: last.format, frameCapacity: 1)!
        end.frameLength = 1
        let completion = await player.scheduleBuffer(end, completionCallbackType: .dataPlayedBack)
        return completion == .dataPlayedBack && !Task.isCancelled
    }

    private func hush() {
        turn += 1; flow.interrupted()
        talking?.cancel(); talking = nil; queue = []; saying = nil
        mouth.stop(); player.stop(); player.play()
        phase = flow.isWorking ? .working : .listening
    }
}

enum Permission {
    static let problem = "Allow the microphone and Speech Recognition for Tether in Settings to talk to your Mac."
    static func ask() async -> Bool {
        let speech = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
        return speech == .authorized ? await AVAudioApplication.requestRecordPermission() : false
    }
}
