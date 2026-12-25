import AppKit
import SwiftUI
import RemoteCore
import HelperCore

/// Choose who does the thinking.
@MainActor
enum BrainWindow {
    private static var window: NSWindow?

    static func show(runtime: HelperRuntime) {
        let w = window ?? NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Brain"
        w.contentViewController = NSHostingController(rootView: BrainView(runtime: runtime))
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        w.center()
        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }
}

struct BrainView: View {
    let runtime: HelperRuntime
    @State private var brain = Brain.claude
    @State private var ai = OtherAI(address: "", model: "")
    @State private var key = ""
    @State private var hasKey = false
    @State private var saved = false

    private static let presets: [(String, OtherAI)] = [
        ("Ollama, free on this Mac", OtherAI(address: "http://localhost:11434/v1", model: "qwen3:8b")),
        ("OpenAI", OtherAI(address: "https://api.openai.com/v1", model: "gpt-6-astra")),
        ("Google Gemini", OtherAI(address: "https://generativelanguage.googleapis.com/v1beta/openai", model: "")),
        ("OpenRouter", OtherAI(address: "https://openrouter.ai/api/v1", model: "")),
    ]

    var body: some View {
        Form {
            Section {
                ForEach(Brain.allCases, id: \.self) { b in
                    let ready = runtime.brains.available.contains(b)
                    Button { choose(b) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: brain == b ? "largecircle.fill.circle" : "circle").foregroundStyle(brain == b ? Color.accentColor : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(b.title).font(.body.weight(.semibold))
                                Text(about(b)).font(.callout).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if !ready, b != .other { Text("Not installed").font(.callout).foregroundStyle(.orange) }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(!ready && b != .other)
                }
            } header: { Text("Who does the thinking") } footer: { Text("What you ask goes to the one you pick, along with web pages and pictures of your screen when it needs them. Simple requests never need one. Coding jobs always use the one you pick in the chat.") }
            if brain == .other {
                Section {
                    Menu("Fill in for…") { ForEach(Self.presets, id: \.0) { p in Button(p.0) { ai = p.1; saved = false } } }
                    TextField("Address", text: $ai.address, prompt: Text("https://…/v1"))
                    TextField("Model", text: $ai.model, prompt: Text("The model's exact name"))
                    if !ai.isOnThisMac { SecureField("Key", text: $key, prompt: Text(hasKey ? "Saved. Type to replace it." : "From the AI's website")) }
                    HStack {
                        if !ai.address.isEmpty, ai.endpoint == nil { Text("The address needs to start with https://, or be on this Mac.").font(.callout).foregroundStyle(.orange) }
                        if saved { Label("Saved", systemImage: "checkmark").foregroundStyle(.green) }
                        Spacer()
                        Button("Save") { save() }.disabled(!ai.isReady).keyboardShortcut(.defaultAction)
                    }
                } header: { Text("Another AI") } footer: {
                    Text("What you ask, and what's on screen when it needs to look, goes to this address. The key is kept in your Keychain. You pay that AI for what you use; one on this Mac is free.")
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { brain = runtime.brains.current; ai = runtime.brains.other; hasKey = runtime.brains.key != nil }
    }

    private func about(_ b: Brain) -> String {
        switch b {
        case .claude: "Through Claude Code, on your Claude plan"
        case .chatgpt: "Through Codex, on your ChatGPT plan"
        case .other: "Any other AI with a key, or a free one on this Mac"
        case .freefall: "Freefall, once it's installed: it sees and clicks by itself"
        }
    }

    private func choose(_ b: Brain) {
        brain = b
        // "Another AI" takes over once it's filled in.
        if b != .other || runtime.brains.other.isReady { runtime.setBrain(b) }
    }

    private func save() {
        runtime.brains.other = ai
        if !key.isEmpty { runtime.brains.key = key; key = "" }
        hasKey = runtime.brains.key != nil
        runtime.setBrain(.other)
        saved = true
    }
}

/// Setting up Tether for Chrome.
@MainActor
enum ChromeSetup {
    private static var folder: URL { HelperPaths.support.appendingPathComponent("Tether for Chrome") }
    static var isInstalled: Bool { FileManager.default.fileExists(atPath: folder.path) }

    /// Puts the extension where Chrome can load it, and tells Chrome where Tether is.
    static func install() throws {
        guard let source = Bundle.main.resourceURL?.appendingPathComponent("chrome-extension"), let host = Bundle.main.resourceURL?.appendingPathComponent("tether-chrome") else { return }
        try FileManager.default.createDirectory(at: HelperPaths.support, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.copyItem(at: source, to: folder)
        try ChromeBridge.install(host: host)
    }

    static var chromeIsThere: Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") != nil
    }

    static func show() {
        NSApp.activate(ignoringOtherApps: true)
        guard chromeIsThere else {
            let a = NSAlert()
            a.messageText = "Chrome isn't on this Mac"
            a.informativeText = "Tether for Chrome needs Google Chrome. Install it, open it once, then choose Set Up Chrome… again.\n\nWithout it, Tether still opens websites in your usual browser."
            a.addButton(withTitle: "Get Chrome"); a.addButton(withTitle: "Not Now")
            if a.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(URL(string: "https://www.google.com/chrome/")!) }
            return
        }
        do { try install() } catch {
            let a = NSAlert(); a.messageText = "Couldn't set up Tether for Chrome"; a.informativeText = error.localizedDescription; a.runModal(); return
        }
        let a = NSAlert()
        a.messageText = "Add Tether to Chrome"
        a.informativeText = "1. In Chrome, go to chrome://extensions (it's copied, so you can paste it).\n2. Turn on Developer mode at the top right.\n3. Click Load unpacked, and choose the “Tether for Chrome” folder that Finder is about to show.\n\nIt lets Tether read and use web pages, including ones you're signed in to, when you ask from your phone."
        a.addButton(withTitle: "Continue"); a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("chrome://extensions", forType: .string)
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }
}
