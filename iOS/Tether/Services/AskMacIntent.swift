import AppIntents
import RemoteCore
import RemoteClient

/// "Hey Siri, ask Tether…" or a Shortcuts action: sends the request to your Mac and speaks the answer.
struct AskMacIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask My Mac"
    static let description = IntentDescription("Sends a request to your paired Mac and returns the answer.")
    static let openAppWhenRun = false
    /// Never from a locked phone: this controls your Mac.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Request", requestValueDialog: "What should your Mac do?")
    var request: String

    @Parameter(title: "Mac name", description: "Optional. Switches Tether to this paired Mac before sending the request. Use its exact name.")
    var macName: String?

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let model = AppModel.shared
        guard model.mac != nil else {
            return .result(value: "", dialog: "Open Tether and pair it with your Mac first.")
        }
        if let macName {
            guard let target = model.macs.uniqueMatch(macName) else {
                return .result(value: "", dialog: "No unique paired Mac matches that name. Check the names in Tether Settings.")
            }
            if model.mac?.id != target.id {
                guard model.canSwitch, !model.addingMac, model.pendingPair == nil else {
                    return .result(value: "", dialog: "Finish the current task, voice session or draft before switching Macs.")
                }
                model.select(target)
                guard model.mac?.id == target.id else {
                    return .result(value: "", dialog: "Tether couldn't switch Macs. Nothing was sent.")
                }
            }
        }
        guard let intended = model.mac?.id, await model.waitUntilConnected(), model.session.mac?.id == intended else {
            return .result(value: "", dialog: "Your Mac isn't reachable. Check it's awake and online.")
        }
        let card = await model.session.askAndWait(request, backend: .mac, folder: nil, timeout: 25)
        model.saveHistory()
        if card?.question != nil {
            return .result(value: "", dialog: "Your Mac needs you to approve something. Open Tether to answer.")
        }
        guard let answer = card?.answer else {
            return .result(value: "", dialog: "Your Mac is still working on it. Open Tether to follow along.")
        }
        return .result(value: answer, dialog: "\(answer)")
    }
}

struct TetherShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ShowTetherIntent(.talk),
                    phrases: ["Talk hands-free with \(.applicationName)", "Start talking to \(.applicationName)"],
                    shortTitle: "Talk to Tether", systemImageName: "waveform")
        AppShortcut(intent: AskMacIntent(),
                    phrases: ["Ask \(.applicationName)", "Ask my Mac with \(.applicationName)", "Tell my Mac with \(.applicationName)"],
                    shortTitle: "Ask My Mac", systemImageName: "waveform")
    }
}
