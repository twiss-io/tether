import Foundation
import Speech
import RemoteClient
import AVFoundation

/// Hold-to-talk speech recognition, entirely on this iPhone.
@MainActor @Observable
final class SpeechService {
    var transcript = ""
    var level: Double = 0        // 0…1, drives the orb's glow
    var isListening = false
    var problem: String?

    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    /// Apple's newer recognizer, when this iPhone has it: quicker, and it never cuts off the last word.
    private var ears: Ears?
    /// Bumped by every press, release and cancel; a start that finishes after a release doesn't open the mic.
    private var press = 0

    func requestAccess() async -> Bool {
        let speech = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
        guard speech == .authorized else { problem = "Allow Speech Recognition in Settings to talk to your Mac."; return false }
        guard await AVAudioApplication.requestRecordPermission() else { problem = "Allow the microphone in Settings to talk to your Mac."; return false }
        return true
    }

    func start() async {
        guard !isListening else { return }
        press += 1
        let mine = press
        transcript = ""
        guard await requestAccess() else { return }
        let language = VoiceLanguage.selected
        let hints = VoiceWords.vocabulary(apps: language.hints)
        guard mine == press else { return }   // released or cancelled while asking for permission
        problem = nil
        if await Ears.isReady(language.locale), let e = await Ears(language.locale, expecting: hints, onText: { [weak self] t in Task { @MainActor in self?.transcript = t } }) {
            guard mine == press else { e.close(); return }        // let go while it was starting
            ears = e
            do { try startAudio { b in e.hear(b) } } catch { problem = "Couldn't start the microphone."; e.close(); ears = nil; stopAudio() }
            return
        }
        guard mine == press else { return }
        guard let recognizer = SFSpeechRecognizer(locale: language.locale), recognizer.isAvailable else {
            if problem == nil { problem = "Speech recognition isn't available right now. You can type instead." }
            return
        }
        guard recognizer.supportsOnDeviceRecognition else {   // your voice never leaves the iPhone
            problem = "On-device speech recognition isn't available for your language on this iPhone. You can type instead."
            return
        }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.contextualStrings = Array(hints.prefix(100))
        req.shouldReportPartialResults = true
        req.requiresOnDeviceRecognition = true
        request = req
        do {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.record, mode: .measurement, options: .duckOthers)
            try audio.setActive(true, options: .notifyOthersOnDeactivation)
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
                req.append(buffer)
                let lvl = Self.rms(buffer)
                Task { @MainActor in self?.level = lvl }
            }
            engine.prepare()
            try engine.start()
            isListening = true
            task = recognizer.recognitionTask(with: req) { [weak self] result, _ in
                guard let text = result?.bestTranscription.formattedString else { return }
                Task { @MainActor in self?.transcript = text }
            }
        } catch {
            problem = "Couldn't start the microphone."
            stopAudio()
        }
    }

    /// Stops listening and returns what was heard.
    func finish() async -> String {
        press += 1
        guard isListening else { transcript = ""; return "" }
        if let e = ears {
            stopAudio()
            let text = await e.finish()
            ears = nil; level = 0; transcript = ""
            return VoiceWords.localCommand(text)
        }
        request?.endAudio()
        try? await Task.sleep(for: .milliseconds(350))   // let the last words land
        let text = transcript
        cancel()
        transcript = ""
        return VoiceWords.localCommand(text)
    }

    func cancel() {
        press += 1
        task?.cancel(); task = nil
        request = nil
        ears?.close(); ears = nil
        stopAudio()
        level = 0
    }

    private func startAudio(_ hear: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.record, mode: .measurement, options: .duckOthers)
        try audio.setActive(true, options: .notifyOthersOnDeactivation)
        let input = engine.inputNode
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { [weak self] buffer, _ in
            hear(buffer)
            let lvl = Self.rms(buffer)
            Task { @MainActor in self?.level = lvl }
        }
        engine.prepare()
        try engine.start()
        isListening = true
    }

    private func stopAudio() {
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        isListening = false
    }

    nonisolated static func rms(_ buffer: AVAudioPCMBuffer) -> Double {
        guard let ch = buffer.floatChannelData?[0] else { return 0 }
        let n = Int(buffer.frameLength)
        guard n > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<n { sum += ch[i] * ch[i] }
        return min(1, Double(sqrt(sum / Float(n))) * 12)
    }
}
