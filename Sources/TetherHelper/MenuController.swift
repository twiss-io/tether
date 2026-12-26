import AppKit
import HelperCore
import RemoteClient

/// The menu bar icon and its menu.
@MainActor
final class MenuController: NSObject, NSMenuDelegate {
    private let runtime: HelperRuntime
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let indicator = IndicatorPanel()
    private var snapshot = HelperSnapshot(phoneName: nil, viewing: false, controlling: false, busy: false)
    private var refreshGeneration = 0

    init(runtime: HelperRuntime) {
        self.runtime = runtime
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        if let appMenu = NSApp.mainMenu?.items.first?.submenu {
            appMenu.insertItem(action("Check for Updates…", #selector(checkForUpdates), key: ""), at: 0)
            appMenu.insertItem(.separator(), at: 1)
        }
        updateIcon()
        runtime.onChange = { [weak self] in self?.refresh() }
        indicator.onStop = { [weak self] in Task { await self?.runtime.server?.stopScreen(byMacUser: true) } }
    }

    func refresh() {
        refreshGeneration += 1
        let gen = refreshGeneration
        Task {
            guard let server = runtime.server else { return }
            let s = await server.snapshot()
            guard gen == refreshGeneration else { return }   // a newer refresh is on its way
            snapshot = s
            NotificationCenter.default.post(name: .tetherLinkChanged, object: s.phoneName)
            updateIcon()
            indicator.show(viewing: snapshot.viewing, controlling: snapshot.controlling, phone: snapshot.phoneName)
        }
    }

    /// A monochrome orbit for light and dark menu bars.
    private static let mark: NSImage = {
        let image = NSImage(size: NSSize(width: 19, height: 18), flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            OrbitMark.draw(in: ctx, rect: CGRect(x: 0.5, y: 0, width: 18, height: 18), compact: true)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Tether"
        return image
    }()

    private func updateIcon() {
        let name = snapshot.controlling ? "cursorarrow.click.2" : snapshot.viewing ? "eye.fill"
            : snapshot.busy ? "iphone.radiowaves.left.and.right" : nil
        item.button?.image = name.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: "Tether") } ?? Self.mark
        item.button?.contentTintColor = snapshot.controlling ? .systemOrange : snapshot.viewing ? .systemBlue : nil
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let status: String
        if let phone = snapshot.phoneName {
            status = snapshot.controlling ? "\(phone) is controlling this Mac" : snapshot.viewing ? "\(phone) is viewing the screen"
                : snapshot.busy ? "\(phone): working on a request" : "\(phone) connected"
        } else { status = "No phone connected" }
        menu.addItem(disabled(status))
        if snapshot.viewing || snapshot.controlling {
            menu.addItem(action("Stop Viewing and Control", #selector(stopScreen), key: ""))
        }
        menu.addItem(.separator())
        menu.addItem(action("Open Tether", #selector(openMain), key: "o"))
        let privacy = action(runtime.privateMode ? "Resume Tether" : "Enter Private Mode", #selector(togglePrivate), key: "")
        privacy.isEnabled = !runtime.changingPrivacy
        menu.addItem(privacy)
        if runtime.privateMode {
            menu.addItem(disabled("Private · Voice, jobs and connections paused"))
            menu.addItem(action("Quit Tether", #selector(quit), key: "q"))
            return
        }
        if let release = runtime.updates.checker.available {
            let title = runtime.updates.canInstall ? "Update Tether to" : "Download Tether"
            let update = action("\(title) \(release.version)…", #selector(installUpdate), key: "")
            update.image = NSImage(systemSymbolName: "arrow.down.circle.fill", accessibilityDescription: nil)
            menu.addItem(update)
        } else {
            menu.addItem(action("Check for Updates…", #selector(checkForUpdates), key: ""))
        }
        let live = action("Live: Talk While It Watches and Acts", #selector(toggleLive), key: "l")
        live.state = runtime.talk?.live == true ? .on : .off
        live.isEnabled = runtime.talk?.wake == nil
        menu.addItem(live)
        let wake = action("Listen for Hey " + (UserDefaults.standard.string(forKey: "wakeName") ?? "Tether"), #selector(toggleWake), key: "")
        wake.state = runtime.talk?.wake == nil ? .off : .on
        wake.isEnabled = runtime.talk?.isOn != true || wake.state == .on
        menu.addItem(wake)
        let speech = action("Speak Replies", #selector(toggleSpeech), key: "")
        speech.state = MacTalk.speakReplies ? .on : .off
        menu.addItem(speech)
        menu.addItem(disabled("Tap \(MacVoice.shortcut) to talk, hold for one request, Esc twice to stop"))
        menu.addItem(.separator())
        menu.addItem(action("Pair a Phone…", #selector(pair), key: "p"))
        let phones = NSMenuItem(title: "Paired Phones", action: nil, keyEquivalent: "")
        let phonesMenu = NSMenu()
        let devices = runtime.devices.all()
        if devices.isEmpty { phonesMenu.addItem(disabled("None yet")) }
        for d in devices {
            let row = NSMenuItem(title: d.name, action: nil, keyEquivalent: "")
            let sub = NSMenu()
            let revoke = action("Revoke “\(d.name)”", #selector(revoke(_:)), key: "")
            revoke.representedObject = d.publicKey
            sub.addItem(revoke)
            row.submenu = sub
            phonesMenu.addItem(row)
        }
        phones.submenu = phonesMenu
        menu.addItem(phones)
        let folders = NSMenuItem(title: "Folders for Claude Code and Codex", action: nil, keyEquivalent: "")
        let foldersMenu = NSMenu()
        for path in runtime.folders.paths {
            let row = NSMenuItem(title: (path as NSString).abbreviatingWithTildeInPath, action: nil, keyEquivalent: "")
            let sub = NSMenu()
            let remove = action("Remove", #selector(removeFolder(_:)), key: "")
            remove.representedObject = path
            sub.addItem(remove)
            row.submenu = sub
            foldersMenu.addItem(row)
        }
        if !runtime.folders.paths.isEmpty { foldersMenu.addItem(.separator()) }
        foldersMenu.addItem(action("Add Folder…", #selector(addFolder), key: ""))
        folders.submenu = foldersMenu
        menu.addItem(folders)
        menu.addItem(.separator())
        let ask = action("Ask Before Acting", #selector(toggleAsk), key: "")
        ask.state = HelperRuntime.askFirst ? .on : .off
        let risky = action("Ask Before Risky Actions", #selector(toggleRisky), key: "")
        risky.state = HelperRuntime.allowRisky ? .off : .on
        risky.toolTip = "Sending, deleting, buying and changing settings. Off: Tether does them without asking, from your phone too."
        menu.addItem(ask)
        menu.addItem(risky)
        menu.addItem(action("Brain: \(runtime.brains.current == .other ? runtime.brains.other.model : runtime.brains.current.title)…", #selector(showBrain), key: "b"))
        menu.addItem(action("Set Up Chrome…", #selector(setUpChrome), key: ""))
        menu.addItem(action("Usage…", #selector(showUsage), key: "u"))
        menu.addItem(action(AppPermissions.shared.notAllowed > 0 ? "Permissions (\(AppPermissions.shared.notAllowed) not allowed)…" : "Permissions…", #selector(permissions), key: ","))
        menu.addItem(.separator())
        menu.addItem(action("Quit Tether", #selector(quit), key: "q"))
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: ""); i.isEnabled = false; return i
    }

    private func action(_ title: String, _ sel: Selector, key: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: key); i.target = self; return i
    }

    @objc private func stopScreen() { Task { await runtime.server?.stopScreen(byMacUser: true) } }
    @objc private func toggleAsk() { HelperRuntime.askFirst.toggle() }
    @objc private func toggleSpeech() { MacTalk.speakReplies.toggle() }
    @objc private func togglePrivate() {
        Task { await runtime.setPrivate(!runtime.privateMode) }
    }

    @objc private func toggleWake() { runtime.talk?.toggleWake() }
    @objc private func toggleLive() { runtime.talk?.toggleLive() }

    @objc private func toggleRisky() {
        if HelperRuntime.allowRisky { HelperRuntime.allowRisky = false; return }
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "Let Tether send, delete and buy without asking?"
        a.informativeText = "Tether will send messages and emails, delete things, make purchases and change settings straight away, whether you ask at this Mac or from your phone. It still never touches password apps or Terminal."
        a.addButton(withTitle: "Don't Ask"); a.addButton(withTitle: "Keep Asking")
        a.alertStyle = .warning
        if a.runModal() == .alertFirstButtonReturn { HelperRuntime.allowRisky = true }
    }
    @objc private func pair() { PairingWindow.show(runtime: runtime) }
    @objc private func permissions() { SetupWindow.show(runtime: runtime) }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func revoke(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? Data, let d = runtime.devices.all().first(where: { $0.publicKey == key }) else { return }
        Task { await runtime.revoke(d) }
    }

    @objc private func addFolder() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        panel.message = "Choose a project folder your phone may run Claude Code or Codex in."
        panel.prompt = "Allow Folder"
        if panel.runModal() == .OK, let url = panel.url { try? runtime.folders.add(url.path); Task { await runtime.server?.pushStatus() } }
    }

    @objc private func removeFolder(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        try? runtime.folders.remove(path)
        Task { await runtime.server?.pushStatus() }
    }

    @objc private func checkForUpdates() {
        if !runtime.privateMode {
            runtime.model.settingsTab = SettingsPane.updatesTab
            runtime.updates.checker.check(manual: true)
        }
        MainWindow.show(runtime: runtime, pane: .settings)
    }

    @objc private func installUpdate() {
        guard !runtime.privateMode else { return }
        runtime.updates.performUpdate()
    }

    @objc private func openMain() { MainWindow.show(runtime: runtime) }
    @objc private func showBrain() { BrainWindow.show(runtime: runtime) }
    @objc private func setUpChrome() { ChromeSetup.show() }
    @objc private func showUsage() { UsageWindow.show(runtime: runtime) }
}
