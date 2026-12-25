import SwiftUI

public struct VoiceSettings: View {
    @AppStorage(VoiceLanguage.key) private var language = VoiceLanguage.system.rawValue
    @AppStorage(VoiceRules.key) private var rules = ""
    #if os(macOS)
    @AppStorage("wakeFollowUp") private var followUp = false
    @AppStorage("wakeName") private var name = "Tether"
    #endif
    public init() {}

    public var body: some View {
        Section("Recognition") {
            Picker("Language", selection: $language) {
                ForEach(VoiceLanguage.allCases, id: \.rawValue) { item in
                    Text(item.title).tag(item.rawValue)
                }
            }
            Text("Applies the next time you speak. Apple may need to download a language model. Use Singapore English for Singlish and Mandarin for Chinese speech.")
                .font(.callout).foregroundStyle(.secondary)
        }
        #if os(macOS)
        Section("Wake phrase") {
            TextField("Name", text: $name)
            Toggle("Listen for follow-ups", isOn: $followUp)
            if followUp {
                Text("For ten seconds after a successful request, nearby speech can start another task without the wake phrase. Say “stop” to close the window.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Text("Choose Listen for Hey \(WakeGate(name: name).name) in the menu bar. Speech is transcribed locally while enabled. Say your command with the phrase or within seven seconds.").font(.callout).foregroundStyle(.secondary)
        }
        #endif
        Section("Personal vocabulary and shortcuts") {
            TextEditor(text: $rules).frame(minHeight: 130)
                .font(.system(.body, design: .monospaced))
            Text("One rule per line. Changes apply on this device next time you start hands-free.\n\nTwists = Twiss\nWork mode = Open Safari and then open Notes")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("While working") {
            Text("Say “show queue”, “cancel last task”, “skip that” or “stop everything”. To replace the current task and queue, say “Stop that, open Safari instead”.")
        }
    }
}
