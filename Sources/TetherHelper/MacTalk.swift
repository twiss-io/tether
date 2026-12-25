@preconcurrency import AVFoundation
import AppKit
import SwiftUI
import RemoteCore
import RemoteClient
import MacTools
import HelperCore

/// Tap ⌃⌥T: talk to this Mac hands-free. It listens, works out when you've finished, does it, shows the answer, and listens again.
/// While it speaks it listens only for you talking over it, which can only make it stop: its own voice never becomes a request.
/// Talk over it or tap ⌃⌥T to cut it short. Say "stop" to stop the job,
/// tap while it's listening or say "that's all" to end. Everything heard stays on this Mac.
@MainActor @Observable
final class MacTalk {
    enum Phase: Equatable { case off, starting, listening, working, speaking }
    private(set) var phase = Phase.off
    private(set) var heard = ""
    private(set) var level = 0.0
    private(set) var said = ""
    static var speakReplies: Bool {
        get { UserDefaults.standard.bool(forKey: "speakReplies") }
        set { UserDefaults.standard.set(newValue, forKey: "speakReplies") }
    }
    private(set) var quiet = true
    private(set) var promptID: UUID?
    private var newFlow: TalkFlow { quiet ? .overlay : TalkFlow(voiceCanApprove: true) }

    private var assignment: AgentAssignment?
    private var assignmentArmed = false
    private var awaitingReply: Bool { assignment != nil || flow.awaitingAnswer }
    private var assignmentDeadline = Date.distantPast

    // Only speech captured after the question appears can approve it.
    func promptDisplayed(_ id: UUID) {
        guard phase != .off, promptID == id, awaitingReply else { return }
        voiceTurn += 1
        ears?.nextTurn(); detector.reset(); heard = ""
        if assignment != nil { assignmentArmed = true } else { flow.listening() }
    }
    var problem: String?
    /// Live: always listening until turned off, with no shortcut and no time limit.
    private(set) var live = false

    @ObservationIgnored private let model: MacModel
    /// Listening and speaking are kept apart: macOS can refuse to set up both in one, and then nothing works.
    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private let speaker = AVAudioEngine()
    @ObservationIgnored private let player = AVAudioPlayerNode()
    /// Only idle wake sessions may skip long silent stretches.
    @ObservationIgnored private let gate = Gate()
    @ObservationIgnored private let mouth = Mouth()
    @ObservationIgnored private var ears: Ears?
    @ObservationIgnored private var detector = TurnDetector()
    var pending: [String] { flow.pending }
    private var flow = TalkFlow(voiceCanApprove: true)
    @ObservationIgnored private var started = Date()
    @ObservationIgnored private var lastHeard = Date()
    @ObservationIgnored private var queue: [String] = []
    @ObservationIgnored private var saying: String?
    @ObservationIgnored private var talking: Task<Void, Never>?
    @ObservationIgnored private var ending = false
    /// One chat for the whole conversation, so "and the next one" follows on.
    @ObservationIgnored private var chat = UUID()
    /// Changes whenever speaking starts or is cut short, so an older speaking task can never reopen the microphone.
    @ObservationIgnored private var voiceTurn = 0
    /// What it said last, to catch its own voice if any still gets through.
    /// What it said in the last little while, to recognise its own voice coming back.
    @ObservationIgnored private var spoken: [(at: Date, text: String)] = []
    private var recentlySaid: String { spoken.filter { Date().timeIntervalSince($0.at) < 20 }.map(\.text).joined(separator: " ") }
    @ObservationIgnored private var idle: Timer?
    /// Switch off once it has finished saying goodbye.
    @ObservationIgnored private var endAfterSpeaking = false
    static let patience: TimeInterval = 30

    init(model: MacModel) { self.model = model }

    var isOn: Bool { phase != .off }

    /// Tapped: cuts an answer short, otherwise turns hands-free on or off.
    private(set) var wake: WakeGate?
    private(set) var wakeUntil: Date?
    private(set) var followingUp = false
    private var followAfterSpeech = false
    private func closeWakeWindow() {
        wake?.closeWindow()
        wakeUntil = nil
        gate.standby = wake != nil
        followingUp = false
        followAfterSpeech = false
    }

    private func offerFollowUp() {
        guard wake?.followUp == true, !awaitingReply, !flow.isWorking, phase != .off else { return }
        followAfterSpeech = false
        // Never promote a background utterance already in progress into a follow-up.
        voiceTurn += 1
        ears?.nextTurn()
        detector.reset()
        heard = ""
        let instant = now
        wake?.finished(at: instant)
        gate.standby = false
        followingUp = true
        wakeUntil = Date().addingTimeInterval(WakeGate.followUpSeconds)
    }

    func toggleWake() {
        if wake != nil { stop(); return }
        guard !isOn else { return }
        wake = WakeGate(name: UserDefaults.standard.string(forKey: "wakeName") ?? "Tether",
                        followUp: UserDefaults.standard.bool(forKey: "wakeFollowUp"))
        live = true
        Task { await start() }
    }

    func toggleLive() {
        if live { stop(); return }
        if isOn { live = true; return }
        live = true
        Task { await start() }
    }

    func toggle() {
        if phase == .speaking { hush(); return }
        if isOn { stop() } else { live = false; Task { await start() } }
    }

    func start() async {
        guard !model.runtime.privateMode, phase == .off else { return }
        // However starting ends, Live never stays switched on without listening.
        defer { if phase == .off { live = false; wake = nil } }
        quiet = !Self.speakReplies; promptID = nil
        phase = .starting; problem = nil; heard = ""; said = ""
        VoicePanel.shared.showTalk(self)
        guard await MacVoice.allowed() else { problem = "Allow the microphone and speech recognition for Tether in System Settings."; phase = .off; VoicePanel.shared.hide(after: 4); return }
        let language = VoiceLanguage.selected
        if !(await Ears.isReady(language.locale)) {
            heard = "Getting the voice ready…"
            guard await Ears.install(language.locale) else { problem = "Hands-free needs Apple's newer speech recognition, which isn't available for your language on this Mac. Hold ⌃⌥T instead."; phase = .off; VoicePanel.shared.hide(after: 5); return }
            heard = ""
        }
        guard phase == .starting else { return }
        let rules = VoiceRules(UserDefaults.standard.string(forKey: VoiceRules.key) ?? "")
        ears = await Ears(language.locale, expecting: VoiceWords.vocabulary(apps: language.hints + [wake?.name ?? "Tether"] + rules.vocabulary + Array(Apps.installed().keys))) { [weak self] t in Task { @MainActor in self?.understood(t) } }
        guard phase == .starting, !model.runtime.privateMode else { ears?.close(); ears = nil; return }
        guard let ears else { problem = "Couldn't start listening."; phase = .off; VoicePanel.shared.hide(after: 4); return }
        do { try startAudio(ears) } catch {
            Self.note("Microphone didn't start: \(error)")
            problem = "The microphone couldn't start. Check that Tether is allowed to use it in System Settings › Privacy & Security › Microphone."
            resetAudio(); stop(); return
        }
        spoken = []; chat = UUID(); started = Date(); lastHeard = Date(); detector = TurnDetector(); flow = newFlow
        flow.rules = rules
        phase = .listening
        // Not driven by the microphone, which is shut while it speaks.
        idle = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.checkIdle() } }
        if !quiet { NSSound(named: "Tink")?.play() }
        if wake == nil { await model.runtime.coordinator.prepare(owner: RequestCoordinator.thisMac, chat: chat) }
        if !quiet { await mouth.warmUp() }
    }

    private func startAudio(_ ears: Ears) throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw MicError.noInput }
        input.removeTap(onBus: 0)
        let gate = gate
        gate.standby = wake != nil
        input.installTap(onBus: 0, bufferSize: 1024, format: format, block: Mic.tap { [weak self] b in
            let db = Ears.level(b)
            if gate.process(level: db, duration: Double(b.frameLength) / b.format.sampleRate) {
                ears.hear(b)
            }
            Task { @MainActor in self?.sound(db) }
        })
        engine.prepare()
        try engine.start()
        guard !quiet else { return }
        // Speaking, apart. If this can't start, answers are still shown in the bubble.
        if !speaker.attachedNodes.contains(player) { speaker.attach(player) }
        speaker.connect(player, to: speaker.mainMixerNode, format: Mouth.format)
        speaker.prepare()
        do { try speaker.start(); player.play() } catch { Self.note("Speaker didn't start: \(error)") }
    }

    private func resetAudio() {
        engine.inputNode.removeTap(onBus: 0)
        if engine.isRunning { engine.stop() }
        player.stop()
        if speaker.isRunning { speaker.stop() }
    }

    enum MicError: Error { case noInput }

    /// What went wrong, for fixing it later: ~/Library/Logs/Tether/voice.log.
    static func note(_ s: String) {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Tether")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = dir.appendingPathComponent("voice.log"), line = Data("\(Date().formatted(.iso8601)) \(s)\n".utf8)
        if let h = try? FileHandle(forWritingTo: f) { h.seekToEndOfFile(); h.write(line); try? h.close() } else { try? line.write(to: f) }
    }

    func stop() {
        assignment = nil; assignmentArmed = false
        closeWakeWindow(); wake = nil; gate.standby = false
        live = false; endAfterSpeaking = false
        guard phase != .off else { return }
        voiceTurn += 1; spoken = []; endAfterSpeaking = false; live = false
        idle?.invalidate(); idle = nil
        talking?.cancel(); talking = nil; queue = []; saying = nil
        mouth.stop()
        resetAudio()
        ears?.close(); ears = nil
        phase = .off; heard = ""; level = 0; flow = newFlow; said = ""; promptID = nil
        if !quiet { NSSound(named: "Pop")?.play() }
        VoicePanel.shared.hide(after: problem == nil ? 1.5 : 5)
    }

    // MARK: Hearing

    private var now: Double { Date().timeIntervalSince(started) }

    private func sound(_ db: Double) {
        guard phase != .off, phase != .starting else { return }
        // Keep the overlay still while waiting, even in a noisy room.
        if wake == nil || wakeUntil != nil || awaitingReply { level = max(0, min(1, (db + 55) / 40)) }
        else if level != 0 { level = 0 }
        switch detector.hear(level: db, at: now) {
        case .none: break
        case .settle:
            let stamp = voiceTurn
            Task {
                if let t = await ears?.settle(), stamp == voiceTurn {
                    detector.understood(t, complete: isComplete(t))
                }
            }
        case .end: Task { await endOfTurn() }
        }
    }

    private func checkIdle() {
        if assignment != nil && assignmentDeadline < Date() {
            assignment = nil; assignmentArmed = false; promptID = nil
            say("Job draft expired.")
        }
        if let wakeUntil, wakeUntil < Date() { closeWakeWindow(); heard = "" }
        if !live, phase == .listening, !flow.isWorking, Date().timeIntervalSince(lastHeard) > Self.patience { stop() }
    }

    private func isComplete(_ text: String) -> Bool {
        wake?.wakeCommand(text) == "" || flow.rules.resolve(text) != text
    }

    private func understood(_ t: String) {
        guard phase != .off else { return }
        detector.understood(t, complete: isComplete(t))
        if phase == .speaking {
            if VoiceWords.isGoodbye(t) { stop(); return }
            // Talking over it stops it. Nothing heard while it speaks is ever sent: the turn starts afresh once it has stopped.
            if let s = saying, VoiceWords.isTalkingOver(t, saying: s + " " + queue.joined(separator: " ")) { hush(quick: true) }
            return
        }
        if wake == nil || wakeUntil != nil || awaitingReply { heard = t }
        lastHeard = Date()
    }

    private func endOfTurn() async {
        guard !ending, let ears, phase != .speaking else { return }
        ending = true
        defer { ending = false }
        let turn = voiceTurn
        let raw = await ears.settle()
        guard turn == voiceTurn else { return }
        // It started speaking meanwhile: what was heard may have its voice in it, so it's dropped.
        guard phase != .speaking, phase != .off else { return }
        ears.nextTurn(); detector.reset()
        guard !raw.isEmpty else { heard = ""; return }
        // A second check that this isn't its own voice.
        if VoiceWords.isOwnVoice(raw, said: recentlySaid, secondsAgo: 0) { heard = ""; return }
        // An answer to a question is taken only exactly as heard, never after editing: "Shall I? Yes" minus its own words would be a yes nobody said.
        let text = awaitingReply ? raw : VoiceWords.withoutOwnWords(raw, said: recentlySaid)
        guard VoiceWords.hasWords(text) else { heard = ""; return }
        lastHeard = Date()
        if wake != nil && !awaitingReply {
            if VoiceWords.isStop(text) || ["stop listening", "stop everything", "停止聆听", "停止聆聽"].contains(VoiceWords.words(text).joined(separator: " ")) {
                closeWakeWindow()
                await handleCommand(text)
                return
            }
            let instant = now
            guard let command = wake?.accept(text, at: instant) else { heard = ""; return }
            gate.standby = false
            followingUp = false
            wakeUntil = command.isEmpty ? Date().addingTimeInterval(7) : nil
            heard = command
            said = ""
            guard !command.isEmpty else { return }
            await handleCommand(command)
        } else {
            await handleCommand(text)
        }
    }

    private func handleCommand(_ text: String) async {
        guard !model.runtime.privateMode else { return }
        if let job = assignment {
            guard assignmentArmed, Date() < assignmentDeadline,
                  VoiceWords.words(text) == ["start", "job"], let folder = job.folder else {
                assignment = nil; assignmentArmed = false; promptID = nil
                say("Job discarded.")
                return
            }
            assignment = nil; assignmentArmed = false; promptID = nil
            do {
                try await model.runtime.coordinator.start(id: UUID(), text: job.task, backend: job.backend, folder: folder,
                                                          owner: RequestCoordinator.thisMac, chat: UUID(), spoken: true)
                say("Job started. Follow it in Agents.")
            } catch let error as CoordinatorError { say(HelperServer.describe(error, job.backend)) }
            catch { say("Couldn’t start that job.") }
            return
        }
        if ["go private", "private mode"].contains(VoiceWords.words(text).joined(separator: " ")) {
            await model.runtime.setPrivate(true)
            return
        }
        if !awaitingReply {
            let command = VoiceWords.withoutGreeting(text)
            if let job = AgentAssignment.parse(command, folders: model.runtime.folders.paths) {
                guard !flow.isWorking else { say("Finish the current request first."); return }
                guard job.folder != nil else { say(job.confirmation); return }
                guard job.confirmation.count <= 105, ApprovalText.visible(job.confirmation) == job.confirmation,
                      VoiceWords.spoken(job.confirmation) == job.confirmation else {
                    say("Use Agents to review this longer task.")
                    return
                }
                assignment = job
                assignmentDeadline = Date().addingTimeInterval(30)
                assignmentArmed = false
                say(job.confirmation + "? Say “start job” or “no”.")
                return
            }
            if let briefing = model.runtime.automations.voice(command) { say(briefing); return }
        }
        await act(flow.heard(text))
    }

    // MARK: Doing

    private func updateFlow(_ card: RequestCard) -> [TalkFlow.Effect] {
        let wasWorking = flow.isWorking
        let effects = flow.update(card)
        if wasWorking && !flow.isWorking && wake != nil {
            gate.standby = true
            guard card.status == .done, wake?.followUp == true else { return effects }
            if quiet || (effects.isEmpty && talking == nil && saying == nil) { offerFollowUp() }
            else { followAfterSpeech = true }
        }
        return effects
    }

    private func act(_ effects: [TalkFlow.Effect]) async {
        for e in effects {
            switch e {
            case .saveRule(let rule): flow.rules = VoiceRules.save(rule)
            case .send(let text):
                phase = .working; said = ""; promptID = nil
                let request = UUID()
                flow.sent(request)
                await model.send(text, chat: chat, backend: .mac, spoken: true, id: request)
                if let c = model.store.cards.first(where: { $0.id == request }) { await act(updateFlow(c)) }
            case .cancel(let id): await model.runtime.coordinator.cancel(id: id, from: RequestCoordinator.thisMac)
            case .answer(let id, let q, let v): await model.runtime.coordinator.answer(id: id, questionId: q, value: v, from: RequestCoordinator.thisMac)
            case .say(let s): say(s)
            case .hush: if !quiet { hush() } else { promptID = nil; said = ""; heard = "" }
            case .end:
                if talking != nil { endAfterSpeaking = true } else { stop() }
                return
            }
        }
    }

    /// Something changed about a request.
    func cardChanged(_ c: RequestCard) {
        guard phase != .off else { return }
        Task {
            guard phase != .off, !model.runtime.privateMode else { return }
            let effects = updateFlow(c)
            if promptID != nil, !awaitingReply {
                promptID = nil; said = ""
                if flow.isWorking { phase = .working }
            }
            await act(effects)
            if !flow.isWorking, queue.isEmpty, saying == nil, phase == .working { phase = .listening }
        }
    }

    // MARK: Speaking

    private func say(_ s: String) {
        guard phase != .off else { return }
        if quiet {
            said = s
            heard = ""
            lastHeard = Date()
            promptID = awaitingReply ? UUID() : nil
            phase = flow.isWorking && !awaitingReply ? .working : .listening
            return
        }
        queue.append(s)
        guard talking == nil else { return }
        voiceTurn += 1
        let turn = voiceTurn
        talking = Task { [weak self] in
            while let self, !Task.isCancelled, !self.queue.isEmpty {
                let line = self.queue.removeFirst()
                self.saying = line
                self.spoken = self.spoken.filter { Date().timeIntervalSince($0.at) < 20 } + [(Date(), line)]
                self.said = (self.said + " " + line).trimmingCharacters(in: .whitespaces)
                self.phase = .speaking
                self.heard = ""
                self.ears?.nextTurn(); self.detector.reset()
                await self.play(line)
            }
            // Cut short or replaced: whoever did that decides what happens next.
            guard let self, !Task.isCancelled, turn == self.voiceTurn else { return }
            if self.endAfterSpeaking { self.talking = nil; self.stop(); return }
            self.saying = nil; self.talking = nil
            // Still counts as speaking until the tail has passed and the turn is reset: nothing heard meanwhile is used.
            await self.listenAgain(turn, arm: true)
        }
    }

    private func play(_ line: String) async {
        var last: AVAudioPCMBuffer?
        for await b in mouth.say(line) {
            guard !Task.isCancelled else { return }
            player.scheduleBuffer(b, completionHandler: nil)
            last = b
        }
        guard let last, !Task.isCancelled else { return }
        _ = await player.scheduleBuffer(AVAudioPCMBuffer(pcmFormat: last.format, frameCapacity: 1)!, completionCallbackType: .dataPlayedBack)
    }

    /// `quick`: they're already talking, so listen again almost at once.
    private func hush(quick: Bool = false) {
        if endAfterSpeaking { stop(); return }            // saying goodbye: cut short, but still off
        voiceTurn += 1
        let turn = voiceTurn
        let wasSpeaking = phase == .speaking
        talking?.cancel(); talking = nil; queue = []; saying = nil
        mouth.stop(); player.stop(); if speaker.isRunning { player.play() }
        assignmentArmed = false
        flow.interrupted()
        if !wasSpeaking { phase = flow.isWorking ? .working : .listening }
        Task { await listenAgain(turn, after: quick ? 150 : 500, arm: false) }
    }

    /// The last of its voice may still be in the room: wait for it, then start a fresh turn, unless it has started speaking again.
    /// `arm`: the last thing said was heard to the end, so a question in it can now be answered.
    private func listenAgain(_ turn: Int, after ms: Int = 500, arm: Bool) async {
        do { try await Task.sleep(for: .milliseconds(ms)) } catch { return }
        guard phase != .off, turn == voiceTurn, talking == nil, queue.isEmpty else { return }
        ears?.nextTurn(); detector.reset(); heard = ""
        lastHeard = Date()
        if phase == .speaking { phase = flow.isWorking ? .working : .listening }
        if arm { if assignment != nil { assignmentArmed = true } else { flow.listening() } }
        if followAfterSpeech { offerFollowUp() }
    }
}

/// Whether what the microphone hears is passed on. Read on the audio thread.
final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var filter: StandbyAudio?
    var standby: Bool {
        get { lock.withLock { filter != nil } }
        set { lock.withLock { filter = newValue ? StandbyAudio() : nil } }
    }

    func process(level: Double, duration: Double) -> Bool {
        lock.withLock { filter?.shouldProcess(level: level, duration: duration) ?? true }
    }
}

/// The bubble while talking hands-free.
struct TalkBubble: View {
    let talk: MacTalk

    private var title: String {
        if let p = talk.problem { return p }
        if talk.quiet, !talk.said.isEmpty, talk.heard.isEmpty || talk.promptID != nil { return talk.said }
        if let wake = talk.wake, talk.wakeUntil == nil, talk.phase == .listening { return "Waiting for “Hey \(wake.name)”" }
        switch talk.phase {
        case .starting: return "Starting…"
        case .listening: return talk.heard.isEmpty ? "Listening…" : talk.heard
        case .working: return talk.heard.isEmpty ? "Working on it…" : talk.heard
        case .speaking: return talk.said
        case .off: return talk.said.isEmpty ? "Stopped listening." : talk.said
        }
    }

    private var hint: String {
        if talk.promptID != nil { return talk.heard.isEmpty ? "Listening for your answer…" : talk.heard }
        if let first = talk.pending.first { return "\(talk.pending.count) queued · Next up — \(first)" }
        if talk.followingUp { return "Listening for a follow-up · Say “stop” to finish" }
        if let wake = talk.wake {
            if talk.phase == .working { return "Say “stop” or “Hey \(wake.name), actually open Safari instead”" }
            return talk.wakeUntil == nil ? "Say “Hey \(wake.name)” · Esc twice to stop" : "Ready for your command"
        }
        if talk.quiet, !talk.said.isEmpty, talk.heard.isEmpty, talk.phase == .listening { return "Listening…" }
        return switch talk.phase {
        case .listening: talk.live ? "Live. Say “thank you” or press Esc twice to stop" : "Tap ⌃⌥T or say “thank you” to stop"
        case .working: "Say “stop” to stop it"
        case .speaking: "Talk over it to cut it short"
        default: ""
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            OrbitBadge(working: talk.phase == .working || talk.phase == .starting,
                       listening: talk.phase == .listening && (talk.wake == nil || talk.wakeUntil != nil || talk.promptID != nil), level: talk.level)
                .frame(width: 38, height: 38).clipShape(.rect(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 6) {
                if talk.quiet, !talk.said.isEmpty, talk.heard.isEmpty || talk.promptID != nil {
                    ViewThatFits(in: .vertical) {
                        Text(title).fixedSize(horizontal: false, vertical: true)
                        ScrollView { Text(title).frame(maxWidth: .infinity, alignment: .leading) }
                    }
                    .font(.body).lineSpacing(2).frame(maxHeight: 75, alignment: .leading).id(title)
                    .task(id: talk.promptID) { if let id = talk.promptID { talk.promptDisplayed(id) } }
                } else {
                    Text(title).font(talk.phase == .listening ? .title3.weight(.medium) : .body).lineLimit(4)
                        .foregroundStyle(talk.problem == nil ? .primary : .secondary)
                }
                if !hint.isEmpty { Text(hint).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(width: 440, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 26))
        .padding(10)
        .animation(.smooth(duration: 0.15), value: talk.level)
    }
}
