import AppKit
import SwiftUI
import HelperCore
import RemoteCore
import MacTools

if CommandLine.arguments.dropFirst().first == "--check" {
    exit(LaunchCheck.run())
}

#if DEBUG
// Debug builds only: `--stream-test <out.h264>` writes 3 s of the live stream for inspection.
let args = CommandLine.arguments
if args.count >= 3, args[1] == "--stream-test" {
    let done = DispatchSemaphore(value: 0)
    Task { await StreamTest.run(output: URL(fileURLWithPath: args[2])); done.signal() }
    done.wait()
    exit(0)
}
// Debug builds only: `--render <folder>` draws each part of the window off-screen into pictures, with sample content.
if args.count >= 3, args[1] == "--render" {
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let runtime = HelperRuntime.sample()
        let m = runtime.model!
        let chat = UUID()
        m.store.currentChat = chat
        let a = UUID(), b = UUID(), c = UUID()
        m.store.addPending(id: a, text: "What's on my calendar tomorrow?", backend: .mac, chat: chat, from: "Sam's iPhone")
        m.store.apply(.answer(id: a, seq: 1, text: "Two things: **Dentist** at 10:00, and **Team catch-up** from 5:00 to 5:15 PM.", status: .done))
        m.store.addPending(id: b, text: "Open YouTube and play the second video", backend: .mac, chat: chat)
        for (i, t) in ["Going to www.youtube.com", "Reading the page", "Clicking"].enumerated() { m.store.apply(.step(id: b, seq: i + 1, text: t)) }
        m.store.apply(.answer(id: b, seq: 4, text: "Playing “Best of lofi hip hop 2021” by Lofi Girl.", status: .done))
        m.store.addPending(id: c, text: "Buy the lamp in my cart", backend: .mac, chat: chat)
        m.store.apply(.step(id: c, seq: 1, text: "Reading the page"))
        m.store.apply(.question(id: c, seq: 2, questionId: "q", kind: .pick, text: "Click “Place your order” on amazon.com?", detail: nil, options: ["Go ahead", "Don't"]))
        for (i, t) in ["Spotify: play my Karaoke playlist", "Fix the failing checkout test"].enumerated() {
            let other = UUID(), id = UUID()
            m.store.addPending(id: id, text: t, backend: i == 0 ? .mac : .claudeCode, chat: other, from: i == 0 ? "Sam's iPhone" : nil)
            m.store.apply(.answer(id: id, seq: 1, text: "Done.", status: .done))
        }
        m.store.currentChat = chat
        runtime.memory.add("My sister is called Mei"); runtime.memory.add("I work from home on Fridays"); runtime.memory.add("Call me Sam")
        runtime.routines.save(Routine(name: "Morning briefing", ask: "Tell me what's on my calendar today and the weather", hour: 8, minute: 30, days: [2, 3, 4, 5, 6]))
        runtime.routines.save(Routine(name: "Wind down", ask: "Play something calm on Spotify at 30% volume", hour: 22, minute: 0))
        for (pane, name) in [(Pane.chats, "chats"), (.routines, "routines"), (.memory, "memory"), (.settings, "settings")] {
            let w = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 1040, height: 680), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true
            w.contentViewController = NSHostingController(rootView: MainView(runtime: runtime, model: m, start: pane))
            w.setFrame(NSRect(x: -4000, y: -4000, width: 1040, height: 680), display: true)
            w.orderFrontRegardless()
            RunLoop.main.run(until: Date().addingTimeInterval(1.5))
            // The window server's own picture of it, glass and all.
            _ = try? Shell.run("/usr/sbin/screencapture", ["-x", "-o", "-l", "\(w.windowNumber)", URL(fileURLWithPath: args[2]).appendingPathComponent(name + ".png").path], timeout: 10)
            w.orderOut(nil)
        }
        let phones = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 780, height: 680), styleMask: [.titled], backing: .buffered, defer: false)
        phones.contentViewController = NSHostingController(rootView: SettingsPane(runtime: runtime, tab: 2))
        phones.setFrame(NSRect(x: -4000, y: -4000, width: 780, height: 680), display: true)
        phones.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        _ = try? Shell.run("/usr/sbin/screencapture", ["-x", "-o", "-l", "\(phones.windowNumber)", URL(fileURLWithPath: args[2]).appendingPathComponent("phones.png").path], timeout: 10)
        phones.orderOut(nil)
        let voice = MacVoice(); voice.transcript = "Put Chrome on the left and Notes on the right"; voice.listening = true
        let host = NSHostingView(rootView: VoiceBubble(voice: voice, model: nil, request: nil, open: {}))
        host.frame = NSRect(x: 0, y: 0, width: 460, height: 140)
        let w = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 460, height: 140), styleMask: [.borderless], backing: .buffered, defer: false)
        w.contentView = host; w.backgroundColor = .darkGray; w.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) { host.cacheDisplay(in: host.bounds, to: rep); try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[2]).appendingPathComponent("voice.png")) }
    }
    exit(0)
}

// Debug builds only: `--ask <words>` runs one everyday request with this app's permissions and prints what happens.
if args.count >= 3, args[1] == "--ask" {
    Task {
        do {
            let runtime = try HelperRuntime.live()
            try await runtime.macHookServer.start()
            try await runtime.chrome.start()
            try await Task.sleep(for: .milliseconds(200))
            let env = ProcessInfo.processInfo.environment
            if let b = env["TETHER_TRY_BRAIN"].flatMap(Brain.init) { runtime.brains.current = b }
            if env["TETHER_TRY_CHROME"] != nil { for _ in 0..<450 where !(await runtime.chrome.isConnected) { try await Task.sleep(for: .milliseconds(100)) } }
            let began = Date(), tryId = UUID()
            for try await e in runtime.backends[.mac]!.run(AgentRequest(id: tryId, text: args[2], folder: nil, resumeToken: args.count > 3 ? args[3] : nil)) {
                FileHandle.standardError.write(Data("\(String(format: "%5.1f", Date().timeIntervalSince(began))) \(e)\n".utf8))
                // Nobody is there to ask: always the last choice ("Don't").
                if case .question(let q, _, _, _, let options) = e { await runtime.backends[.mac]!.answer(id: tryId, questionId: q, value: "\(options.count - 1)") }
            }
        } catch { FileHandle.standardError.write(Data("error: \(error)\n".utf8)) }
        exit(0)
    }
    NSApplication.shared.setActivationPolicy(.accessory)
    NSApplication.shared.run()
}
#endif

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
