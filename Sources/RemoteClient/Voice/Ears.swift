@preconcurrency import AVFoundation
import Foundation
import Speech
import CoreMedia

public enum VoiceLanguage: String, CaseIterable, Sendable {
    case system, english = "en-US", singapore = "en-SG", mandarin = "zh-CN", taiwan = "zh-TW"

    public static let key = "speechRecognitionLanguage"
    public static var selected: Self { Self(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .system }
    public var locale: Locale { self == .system ? .current : Locale(identifier: rawValue) }
    public var title: String {
        switch self {
        case .system: "Device language"
        case .english: "English (US)"
        case .singapore: "English (Singapore)"
        case .mandarin: "Mandarin (Simplified)"
        case .taiwan: "Mandarin (Traditional)"
        }
    }
    public var hints: [String] {
        switch self {
        case .singapore: ["can help me", "lah", "leh"]
        case .mandarin: ["帮我打开", "停止", "日历", "备忘录", "提醒事项"]
        case .taiwan: ["幫我打開", "停止", "日曆", "備忘錄", "提醒事項"]
        default: []
        }
    }
}

/// Speech to text on this device, as it's spoken. Nothing is sent anywhere.
public final class Ears: @unchecked Sendable {
    private let transcriber: SpeechTranscriber
    private let analyzer: SpeechAnalyzer
    private let format: AVAudioFormat
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let inputs: AsyncStream<AnalyzerInput>
    private var reader: Task<Void, Never>?
    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private var final = "", guess = ""
    /// How much sound has gone in, in the engine's samples.
    private var fed: Int64 = 0, from: Int64 = 0
    private let onText: @Sendable (String) -> Void

    static func locale(_ wanted: Locale) async -> Locale? {
        guard SpeechTranscriber.isAvailable else { return nil }
        if let match = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) { return match }
        // Singapore English is not a separate speech model on every OS version.
        if wanted.language.languageCode == .english && wanted.region?.identifier == "SG" {
            return await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-GB"))
        }
        return nil
    }
    private static func module(_ l: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: l, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
    }

    /// This device can do it in this language, with everything it needs already here.
    public static func isReady(_ wanted: Locale = .current) async -> Bool {
        guard let l = await locale(wanted) else { return false }
        // A language other apps use is here, but says only "supported" until this app has claimed it too.
        if await SpeechTranscriber.installedLocales.contains(where: { $0.identifier == l.identifier }) { return true }
        return await AssetInventory.status(forModules: [module(l)]) == .installed
    }

    /// Fetches the language from Apple if it isn't here. False: not possible on this device.
    @discardableResult
    public static func install(_ wanted: Locale = .current) async -> Bool {
        guard let l = await locale(wanted) else { return false }
        do {
            if let r = try await AssetInventory.assetInstallationRequest(supporting: [module(l)]) { try await r.downloadAndInstall() }
            return await AssetInventory.status(forModules: [module(l)]) == .installed
        } catch { return false }
    }

    /// Nil: not available here. `onText` gets everything said since the last `nextTurn`.
    /// `expecting`: words to listen out for, like app names, which it would otherwise often get wrong.
    public init?(_ wanted: Locale = .current, expecting: [String] = [], onText: @escaping @Sendable (String) -> Void) async {
        guard await Self.isReady(wanted), await Self.install(wanted), let l = await Self.locale(wanted) else { return nil }
        let t = Self.module(l)
        guard let f = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [t]) else { return nil }
        transcriber = t; format = f; self.onText = onText
        analyzer = SpeechAnalyzer(modules: [t], options: .init(priority: .userInitiated, modelRetention: .processLifetime))
        (inputs, input) = AsyncStream.makeStream()
        do { try await analyzer.prepareToAnalyze(in: f); try await analyzer.start(inputSequence: inputs) } catch { return nil }
        if !expecting.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = expecting
            try? await analyzer.setContext(context)
        }
        reader = Task { [weak self, transcriber] in
            do { for try await r in transcriber.results { self?.took(String(r.text.characters), final: r.isFinal, ends: r.range.end) } } catch {}
        }
    }

    private func took(_ t: String, final isFinal: Bool, ends: CMTime) {
        let now = lock.withLock { () -> String? in
            guard ends.isValid, ends.convertScale(CMTimeScale(format.sampleRate), method: .default).value > from else { return nil }
            if isFinal { final += t; guess = "" } else { guess = t }
            return final + guess
        }
        guard let now else { return }
        onText(now.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public var text: String { lock.withLock { final + guess }.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Sound from the microphone, in any format. One thread at a time.
    public func hear(_ b: AVAudioPCMBuffer) {
        guard b.frameLength > 0 else { return }
        if converter?.inputFormat != b.format { converter = AVAudioConverter(from: b.format, to: format); converter?.primeMethod = .none }
        let room = AVAudioFrameCount((Double(b.frameLength) * format.sampleRate / b.format.sampleRate).rounded(.up)) + 32
        guard let converter, let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: room) else { return }
        nonisolated(unsafe) var given = false
        nonisolated(unsafe) let source = b
        converter.convert(to: out, error: nil) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true; status.pointee = .haveData
            return source
        }
        guard out.frameLength > 0 else { return }
        lock.withLock { fed += Int64(out.frameLength) }
        input.yield(AnalyzerInput(buffer: out))
    }

    /// Everything said so far: waits for the words still being worked out, which takes a moment after the sound stops.
    public func settle() async -> String {
        let clock = ContinuousClock(), start = clock.now
        var last = text, steady = clock.now
        while clock.now - start < .milliseconds(700) {
            try? await Task.sleep(for: .milliseconds(40))
            let now = text
            if now != last { last = now; steady = clock.now }
            else if clock.now - steady >= .milliseconds(lock.withLock { guess.isEmpty } ? 60 : 220) { break }
        }
        return text
    }

    /// Starts again with nothing said. Words from before now that are still being worked out are left out.
    public func nextTurn() { lock.withLock { final = ""; guess = ""; from = fed } }

    /// The microphone is off: the last words, and the end.
    public func finish() async -> String {
        input.finish()
        try? await analyzer.finalizeAndFinishThroughEndOfInput()
        await reader?.value
        return text
    }

    public func close() {
        input.finish()
        reader?.cancel()
        Task { [analyzer] in await analyzer.cancelAndFinishNow() }
    }

    /// How loud a bit of sound is, in dBFS.
    public static func level(_ b: AVAudioPCMBuffer) -> Double {
        guard let c = b.floatChannelData?[0], b.frameLength > 0 else { return -100 }
        var sum: Float = 0
        for i in 0..<Int(b.frameLength) { sum += c[i] * c[i] }
        return Double(10 * log10(max(sum / Float(b.frameLength), 1e-10)))
    }
}

/// Text to speech on this device, as sound the app plays itself (so the microphone can tell it apart from you).
public final class Mouth: @unchecked Sendable {
    public static let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
    private let synth = AVSpeechSynthesizer()
    private let lock = NSLock()
    private var converter: AVAudioConverter?
    public init() {}

    /// The best voice on this device for the language: premium, then enhanced, then the ordinary one.
    public static func voice(_ language: String = AVSpeechSynthesisVoice.currentLanguageCode()) -> AVSpeechSynthesisVoice? {
        let better = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == language && $0.quality != .default && !$0.voiceTraits.contains(.isNoveltyVoice) }
        return better.max { $0.quality.rawValue < $1.quality.rawValue } ?? AVSpeechSynthesisVoice(language: language)
    }

    /// The sound of a sentence, in pieces as they're made.
    public func say(_ text: String) -> AsyncStream<AVAudioPCMBuffer> {
        let (stream, out) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        let u = AVSpeechUtterance(string: text)
        u.voice = Self.voice()
        synth.write(u) { [weak self] b in
            guard let self, let b = b as? AVAudioPCMBuffer, b.frameLength > 0 else { out.finish(); return }
            if let c = lock.withLock({ self.convert(b) }) { nonisolated(unsafe) let c = c; out.yield(c) }
        }
        return stream
    }

    public func stop() { synth.stopSpeaking(at: .immediate) }

    /// The first sentence takes half a second longer while the voice loads, so load it before it's needed.
    public func warmUp() async { for await _ in say(" ") {} }

    private func convert(_ b: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if converter?.inputFormat != b.format { converter = AVAudioConverter(from: b.format, to: Self.format); converter?.primeMethod = .none }
        let room = AVAudioFrameCount(Double(b.frameLength) * Self.format.sampleRate / b.format.sampleRate) + 64
        guard let converter, let out = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: room) else { return nil }
        nonisolated(unsafe) var fed = false
        nonisolated(unsafe) let source = b
        converter.convert(to: out, error: nil) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true; status.pointee = .haveData
            return source
        }
        return out.frameLength > 0 ? out : nil
    }
}
