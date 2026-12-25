import AppKit
import RemoteCore
import HelperCore
import MacTools

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var runtime: HelperRuntime?
    private var menu: MenuController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = AppMenu.make(appName: "Tether")
        // Older builds don't take the instance lock yet.
        if let id = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: {
               $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && $0.isFinishedLaunching && !$0.isTerminated
           }) {
            startupFailure("Tether is already running. Open it from the menu bar, or quit that copy before starting this one.")
            return
        }
        Task {
            do {
                let runtime = try HelperRuntime.live()
                self.runtime = runtime
                try await runtime.start()
                menu = MenuController(runtime: runtime)
                menu?.refresh()
                VoicePanel.shared.onOpen = { MainWindow.show(runtime: runtime, pane: .chats) }
                if CommandLine.arguments.contains("--permissions") {
                    SetupWindow.show(runtime: runtime)
                } else if runtime.devices.all().isEmpty {
                    if SetupWindow.needsIntroduction { SetupWindow.show(runtime: runtime, introduction: true) }
                    else { MainWindow.show(runtime: runtime) }
                }
            } catch is KeychainError {
                startupFailure("Tether couldn’t access this Mac’s pairing key. Unlock your login keychain and reopen Tether. Allow access to the existing key if macOS asks.")
            } catch let error as POSIXError where error.code == .EAGAIN {
                startupFailure("Another copy of Tether is running. Quit it from the menu bar before reopening this copy.")
            } catch {
                startupFailure("Check that Tether can write to its Application Support folder and that port \(HelperRuntime.port) is available.\n\n\(error.localizedDescription)")
            }
        }
    }

    private func startupFailure(_ explanation: String) {
        let alert = NSAlert()
        alert.messageText = "Tether couldn’t start"
        alert.informativeText = explanation
        alert.addButton(withTitle: "Quit")
        if Bundle.main.bundleURL.pathExtension == "app" { alert.addButton(withTitle: "Reopen Tether") }
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertSecondButtonReturn { Self.reopen() }
        else { NSApp.terminate(nil) }
    }

    /// Opening the app again: the menu bar icon may be hidden (behind the notch, say), so always show something.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard let runtime, menu != nil else { return true }
        MainWindow.show(runtime: runtime)
        return false
    }

    /// Stop agents and close phone connections before quitting, without blocking the main thread.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let runtime else { return .terminateNow }
        Task {
            await runtime.stop()
            // Leave no agent running. With none, this quits at once; any slower and macOS gives up on Quit & Reopen.
            await ProcessRegistry.shared.stopAll(grace: 3)
            if self.menu != nil { runtime.model.flush() }
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// Quits, and opens a fresh copy once this one is gone (Screen Recording only takes effect in a new process).
    static func reopen() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open \"$2\"", "sh",
                       "\(ProcessInfo.processInfo.processIdentifier)", Bundle.main.bundlePath]
        guard (try? p.run()) != nil else { return }
        NSApp.terminate(nil)
    }
}
