import Foundation

/// No follow-up window, approvals or unaddressed requests while the app is hidden.
public enum BackgroundVoice {
    public static let preference = "continueHandsFree"
    public static let duration: Duration = .seconds(15 * 60)

    public static func command(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if VoiceWords.words(trimmed) == ["stop", "listening"] { return "stop listening" }
        guard let command = WakeGate(name: "Tether").wakeCommand(trimmed),
              VoiceWords.hasWords(command), !VoiceWords.isApproval(command) else { return nil }
        return command
    }
}
