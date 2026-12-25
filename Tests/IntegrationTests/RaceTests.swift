import Foundation
import Testing
import RemoteCore
@testable import HelperCore

/// The same everyday requests through Tether's real engine, with Claude and with Freefall, on this Mac's real screen.
/// Runs only when RACE=1: it moves windows, opens Notes and searches in Safari.
@Test(.timeLimit(.minutes(15))) func raceOnThisMac() async throws {
    guard ProcessInfo.processInfo.environment["RACE"] == "1" else { return }
    let app = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("build/Tether.app/Contents/Resources")
    let tasks = ProcessInfo.processInfo.environment["TASKS"].map { $0.components(separatedBy: "|") } ?? ["Put Safari on the left and Notes on the right",
                 "Open Notes and make a new note that says Tether test",
                 "In Safari, search for the weather in Singapore",
                 "What's the name of the window in front?"]
    let brains = (ProcessInfo.processInfo.environment["BRAINS"] ?? "claude,freefall").split(separator: ",").compactMap { Brain(rawValue: String($0)) }
    for brain in brains {
        let server = HookServer(socketURL: URL(fileURLWithPath: "/tmp/race-\(UUID().uuidString.prefix(6)).sock"))
        try await server.start()
        let store = BrainStore(defaults: UserDefaults(suiteName: "race-\(UUID())")!, service: "io.tethermac.race")
        store.current = brain
        let b = MacBackend(brains: store, chrome: nil, toolsExecutable: app.appendingPathComponent("tether-tools"), hookExecutable: app.appendingPathComponent("remote-hook"),
                           hookServer: server, workspace: FileManager.default.temporaryDirectory.appendingPathComponent("race-ws-\(UUID())"))
        await b.prepare(resumeToken: nil)                 // as when you open the app
        try await Task.sleep(for: .seconds(4))
        for text in tasks {
            let id = UUID(), began = Date()
            var steps: [String] = [], answer = "", how = "", asked: [String] = []
            for try await e in b.run(AgentRequest(id: id, text: text, folder: nil, resumeToken: nil)) {
                switch e {
                case .step(let s): steps.append(s)
                case .usage(let h, _): how = h
                case .question(let q, _, let t, _, let options):
                    asked.append(t)
                    // The harmless things asked here are agreed to, as the person would.
                    await b.answer(id: id, questionId: q, value: options.isEmpty ? "y" : "0")
                case .finished(let t, let s): answer = "\(s): \(t)"
                default: break
                }
            }
            print(String(format: "RACE %@ | %5.1fs | %@ | %d steps | asked %d | %@ | %@", brain.rawValue, Date().timeIntervalSince(began), how, steps.count, asked.count, text, String(answer.prefix(110)).replacingOccurrences(of: "\n", with: " ")))
            try await Task.sleep(for: .seconds(2))
            if brain == .claude { await b.prepare(resumeToken: nil); try await Task.sleep(for: .seconds(3)) }
        }
        await b.stopWaiting(); await server.stop()
    }
}
