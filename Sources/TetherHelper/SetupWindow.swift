import AppKit
import SwiftUI
import Combine
import ApplicationServices
import EventKit
import HelperCore

@MainActor
enum Permissions {
    static var accessibility: Bool { AXIsProcessTrusted() }
    static var screenRecording: Bool { CGPreflightScreenCaptureAccess() }
    static var calendar: EKAuthorizationStatus { EKEventStore.authorizationStatus(for: .event) }
    static var claude: Bool { BrainStore().problem == nil }

    static func open(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
}

/// Every permission, whether it's allowed, and a way to fix it.
@MainActor
enum SetupWindow {
    private static var window: NSWindow?

    private static let introductionKey = "finishedPermissionsIntroduction"
    static var needsIntroduction: Bool { !UserDefaults.standard.bool(forKey: introductionKey) }

    static func show(runtime: HelperRuntime, introduction: Bool = false) {
        let w = window ?? NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 680), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = "Tether Permissions"
        w.contentViewController = NSHostingController(rootView: SetupView(runtime: runtime, onClose: {
            window?.close()
            if introduction {
                UserDefaults.standard.set(true, forKey: introductionKey)
                MainWindow.show(runtime: runtime)
            }
        }, introduction: introduction))
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        w.setContentSize(NSSize(width: 520, height: min(680, (NSScreen.main?.visibleFrame.height ?? 680) - 60)))
        w.center()
        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }
}

struct SetupView: View {
    let runtime: HelperRuntime
    let onClose: (() -> Void)?
    var introduction = false
    @State private var ax = Permissions.accessibility
    @State private var screen = Permissions.screenRecording
    @State private var trusted = false
    @State private var calendar = Permissions.calendar
    @State private var ask = HelperRuntime.askFirst
    @State private var chrome = false
    private let apps = AppPermissions.shared
    private let tick = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    private var missing: Int { [ax, trusted, calendar == .fullAccess, screen].filter { !$0 }.count + apps.notAllowed }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: missing == 0 ? "checkmark.seal.fill" : "hand.raised")
                    .font(.title).foregroundStyle(.primary)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Choose what Tether can access").font(.headline)
                    Text(apps.asking.map { "Review the request for \($0.name)." } ?? "Allow only the tools you want. You can change these choices later.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if apps.asking != nil { ProgressView().controlSize(.small) }
            }
            .padding(20)
            Form {
                Section("Mac controls and services") {
                    row("accessibility", "Accessibility", "Move windows, click and type", ax ? .allowed : .unknown) {
                        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
                        Permissions.open("Privacy_Accessibility")
                    }
                    row("sparkles", "Brain", "Claude, ChatGPT or another AI, for anything that needs thought", trusted ? .allowed : .unknown) {
                        BrainWindow.show(runtime: runtime)
                    }
                    row("calendar", "Calendar", "Read and add events", calendar == .fullAccess ? .allowed : calendar == .notDetermined ? .unknown : .denied) {
                        if calendar == .notDetermined {
                            Task { _ = try? await EKEventStore().requestFullAccessToEvents(); calendar = Permissions.calendar }
                        } else { Permissions.open("Privacy_Calendars") }
                    }
                    row("rectangle.dashed.badge.record", "Screen Recording", "Pictures of results and the live screen. Reopen Tether after allowing.", screen ? .allowed : .unknown) {
                        _ = CGRequestScreenCaptureAccess()
                        Permissions.open("Privacy_ScreenCapture")
                    }
                }
                Section("Approvals") {
                    Toggle(isOn: $ask) {
                        Text("Ask before acting")
                        Text(ask
                             ? "Review supported assistant actions before they run. Direct mouse and keyboard control is separate."
                             : "The assistant can act without asking first. Turn this on to review supported actions.")
                    }
                    .onChange(of: ask) { HelperRuntime.askFirst = ask }
                }
                TrustedActionsSection(runtime: runtime)
                Section("Files and personal info") { ForEach(apps.info) { item($0) } }
                Section("Apps Tether can control") { ForEach(apps.apps) { item($0) } }
                if apps.notAllowed > 0 {
                    Section {
                        Button("Review all app and file requests…") { apps.askForEverything() }
                            .disabled(apps.asking != nil)
                    } footer: {
                        Text("macOS will ask about each remaining app, folder or service in turn.")
                    }
                }
                Section("Connections") {
                    LabeledContent {
                        if chrome { Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green) } else { Button("Set Up…") { ChromeSetup.show() } }
                    } label: {
                        Text("Tether for Chrome")
                        Text("For using websites, with any brain")
                    }
                    LabeledContent {
                        Button("Check in Settings") { Permissions.open("Privacy_LocalNetwork") }
                    } label: {
                        Text("Local Network")
                        Text("macOS doesn't tell Tether whether this one is on")
                    }
                }
            }
            .formStyle(.grouped)
            if !screen || onClose != nil {
                HStack {
                    if !screen { Button("Reopen Tether") { AppDelegate.reopen() } }
                    Spacer()
                    if let onClose {
                        Button(introduction ? "Continue to Tether" : "Done", action: onClose)
                            .keyboardShortcut(.defaultAction)
                    }
                }
                .padding(16)
            }
        }
        .frame(minWidth: 420, minHeight: onClose == nil ? 240 : 420)
        .onAppear { trusted = Permissions.claude }
        .onReceive(tick) { _ in
            ax = Permissions.accessibility; calendar = Permissions.calendar; screen = Permissions.screenRecording
            trusted = Permissions.claude; ask = HelperRuntime.askFirst
            Task { await apps.refresh(); chrome = await runtime.chrome.isConnected }
        }
    }

    private func row(_ symbol: String, _ title: String, _ detail: String, _ status: AppPermissions.Status, fix: @escaping () -> Void) -> some View {
        LabeledContent {
            badge(status, fix: fix)
        } label: {
            Label { Text(title); Text(detail) } icon: { Image(systemName: symbol) }
        }
    }

    private func item(_ i: AppPermissions.Item) -> some View {
        let status = apps.status[i.id] ?? .unknown
        return LabeledContent {
            if apps.asking == i { ProgressView().controlSize(.small) }
            else {
                // macOS asks only once; after a no, the switch is in System Settings.
                badge(status) {
                    if status == .unknown { apps.askFor(i); return }
                    let pane = switch i.kind {
                    case .reminders: "Privacy_Reminders"
                    case .contacts: "Privacy_Contacts"
                    case .folder: "Privacy_FilesAndFolders"
                    case .app: "Privacy_Automation"
                    }
                    Permissions.open(pane)
                    if case .folder = i.kind { apps.askFor(i) }
                }
            }
        } label: {
            Label { Text(i.name) } icon: { Image(nsImage: i.icon).resizable().frame(width: 20, height: 20) }
        }
    }

    @ViewBuilder private func badge(_ s: AppPermissions.Status, fix: @escaping () -> Void) -> some View {
        switch s {
        case .allowed: Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .denied: HStack { Text("Not allowed").foregroundStyle(.orange); Button("Settings…", action: fix) }
        case .unknown: Button("Allow…", action: fix)
        }
    }
}
