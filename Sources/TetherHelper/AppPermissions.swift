import AppKit
import Contacts
import EventKit

/// macOS's one-time permissions for apps, files and personal info: what's allowed, and asking for them,
/// one by one or all together while you're at the Mac (so none come up in the middle of a request).
@MainActor @Observable
final class AppPermissions {
    static let shared = AppPermissions()

    enum Status: String { case allowed, denied, unknown }
    enum Kind: Equatable { case reminders, contacts, folder(URL), app(URL) }
    struct Item: Identifiable, Equatable {
        let id: String, name: String, kind: Kind
        var icon: NSImage {
            switch kind {
            case .app(let url), .folder(let url): NSWorkspace.shared.icon(forFile: url.path)
            case .reminders: Self.appIcon("com.apple.reminders")
            case .contacts: Self.appIcon("com.apple.AddressBook")
            }
        }
        private static func appIcon(_ id: String) -> NSImage {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSImage()
        }
    }

    let info: [Item]
    let apps: [Item]
    var all: [Item] { info + apps }
    private(set) var status: [String: Status] = [:]
    /// What's being asked about right now.
    private(set) var asking: Item?
    /// The whole list has been asked about once.
    private(set) var done = UserDefaults.standard.bool(forKey: "askedForApps")

    var notAllowed: Int { all.filter { status[$0.id] != .allowed }.count }

    private static let common = ["com.apple.finder", "com.apple.systemevents", "com.apple.Safari", "com.google.Chrome", "com.apple.Notes",
                                 "com.apple.iCal", "com.apple.reminders", "com.apple.AddressBook", "com.apple.mail", "com.apple.MobileSMS",
                                 "com.apple.Music", "com.spotify.client", "com.apple.Terminal", "com.apple.Preview", "com.apple.TextEdit",
                                 "com.apple.Photos", "com.apple.shortcuts", "com.apple.systempreferences", "com.apple.iWork.Pages",
                                 "com.apple.iWork.Numbers", "com.apple.iWork.Keynote", "com.microsoft.Word", "com.microsoft.Excel",
                                 "com.microsoft.Powerpoint", "com.microsoft.Outlook"]

    private init() {
        let fm = FileManager.default
        info = [Item(id: "reminders", name: "Reminders list", kind: .reminders), Item(id: "contacts", name: "Contacts list", kind: .contacts)]
            + [("Desktop", FileManager.SearchPathDirectory.desktopDirectory), ("Documents", .documentDirectory), ("Downloads", .downloadsDirectory)]
            .map { Item(id: "folder." + $0.0, name: $0.0 + " folder", kind: .folder(fm.urls(for: $0.1, in: .userDomainMask)[0])) }
        apps = Self.common.compactMap { id in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map {
                Item(id: id, name: fm.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: ""), kind: .app($0))
            }
        }
        // Answers from before this list existed, which kept only the names of the ones refused.
        if UserDefaults.standard.object(forKey: "appPermissions") == nil, let refused = UserDefaults.standard.stringArray(forKey: "deniedApps") {
            for item in info + apps where !refused.contains(item.name) { status[item.id] = .allowed }
        }
        for (id, s) in UserDefaults.standard.dictionary(forKey: "appPermissions") as? [String: String] ?? [:] { status[id] = Status(rawValue: s) }
    }

    /// Updates what can be checked without bringing up a question. Apps that aren't running keep their last known answer.
    func refresh() async {
        set("reminders", Self.status(EKEventStore.authorizationStatus(for: .reminder) == .fullAccess, EKEventStore.authorizationStatus(for: .reminder) == .notDetermined))
        set("contacts", Self.status(CNContactStore.authorizationStatus(for: .contacts) == .authorized, CNContactStore.authorizationStatus(for: .contacts) == .notDetermined))
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        for item in apps where running.contains(item.id) && asking != item {
            let id = item.id
            let s = await Task.detached { Self.permission(id, ask: false) }.value
            if s != OSStatus(procNotFound) { set(id, Self.status(s)) }
        }
    }

    func askForEverything() {
        guard asking == nil else { return }
        Task {
            for item in all where status[item.id] != .allowed { await ask(item) }
            asking = nil
            done = true
            UserDefaults.standard.set(true, forKey: "askedForApps")
        }
    }

    func askFor(_ item: Item) {
        guard asking == nil else { return }
        Task { await ask(item); asking = nil }
    }

    private func ask(_ item: Item) async {
        asking = item
        switch item.kind {
        case .reminders: _ = try? await EKEventStore().requestFullAccessToReminders(); await refresh()
        case .contacts: _ = try? await CNContactStore().requestAccess(for: .contacts); await refresh()
        case .folder(let url):
            // Just opening the folder brings up the question.
            let ok = await Task.detached { (try? FileManager.default.contentsOfDirectory(atPath: url.path)) != nil }.value
            set(item.id, ok ? .allowed : .denied)
        case .app(let url):
            // An app has to be running to be asked about. One we had to open is opened out of sight and closed again.
            var opened: NSRunningApplication?
            if NSRunningApplication.runningApplications(withBundleIdentifier: item.id).isEmpty {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = false; config.hides = true; config.addsToRecentItems = false
                opened = try? await NSWorkspace.shared.openApplication(at: url, configuration: config)
            }
            let id = item.id
            var s = OSStatus(procNotFound)
            for _ in 0..<12 where s == OSStatus(procNotFound) {
                try? await Task.sleep(for: .milliseconds(500))
                s = await Task.detached { Self.permission(id, ask: true) }.value
            }
            set(id, Self.status(s))
            opened?.terminate()
        }
    }

    private nonisolated static func permission(_ id: String, ask: Bool) -> OSStatus {
        AEDeterminePermissionToAutomateTarget(NSAppleEventDescriptor(bundleIdentifier: id).aeDesc, typeWildCard, typeWildCard, ask)
    }

    private static func status(_ s: OSStatus) -> Status { s == noErr ? .allowed : s == OSStatus(errAEEventNotPermitted) ? .denied : .unknown }
    private static func status(_ allowed: Bool, _ notAsked: Bool) -> Status { allowed ? .allowed : notAsked ? .unknown : .denied }

    private func set(_ id: String, _ s: Status) {
        guard status[id] != s else { return }
        status[id] = s
        UserDefaults.standard.set(status.mapValues(\.rawValue), forKey: "appPermissions")
    }
}
