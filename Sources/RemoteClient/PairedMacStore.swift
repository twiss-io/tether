import Foundation

public struct PairedMac: Codable, Equatable, Sendable, Identifiable {
    /// The Mac's identity key: what the phone pins.
    public var id: Data
    public var name: String
    public var host: String
    public var port: UInt16
    /// Where to reach the Mac away from home, if it has a relay.
    public var relay: String?
    public init(id: Data, name: String, host: String, port: UInt16, relay: String? = nil) {
        self.id = id; self.name = name; self.host = host; self.port = port; self.relay = relay
    }
}

public final class PairedMacStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let key = "pairedMacs"
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public var macs: [PairedMac] {
        (defaults.data(forKey: key)).flatMap { try? JSONDecoder().decode([PairedMac].self, from: $0) } ?? []
    }

    public func save(_ m: PairedMac) {
        write(macs.filter { $0.id != m.id } + [m])
    }

    public var selected: PairedMac? {
        let all = macs
        let selectedID = defaults.data(forKey: "selectedMac")
        return all.first { $0.id == selectedID } ?? all.first
    }

    /// A spoken name must identify exactly one pinned Mac. Do not fall back to
    /// the selected Mac when a requested destination is missing or ambiguous.
    public func uniqueMatch(_ name: String) -> PairedMac? {
        let target = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return nil }
        let matches = macs.filter { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(target) == .orderedSame }
        return matches.count == 1 ? matches[0] : nil
    }

    public func select(_ m: PairedMac) {
        guard macs.contains(where: { $0.id == m.id }) else { return }
        defaults.set(m.id, forKey: "selectedMac")
    }

    public func seen(_ m: PairedMac, at date: Date) {
        defaults.set(date, forKey: "lastSeen." + m.id.base64EncodedString())
    }

    public func lastSeen(_ m: PairedMac) -> Date? {
        defaults.object(forKey: "lastSeen." + m.id.base64EncodedString()) as? Date
    }

    public func remove(_ m: PairedMac) {
        write(macs.filter { $0.id != m.id })
        if defaults.data(forKey: "selectedMac") == m.id { defaults.removeObject(forKey: "selectedMac") }
        defaults.removeObject(forKey: "lastSeen." + m.id.base64EncodedString())
    }

    private func write(_ list: [PairedMac]) { defaults.set(try? JSONEncoder().encode(list), forKey: key) }
}

/// Use the pinned public identity, never a mutable hostname or display name.
@MainActor public struct MacHistories {
    public let directory: URL
    public init(directory: URL) { self.directory = directory }
    private func folder(_ mac: PairedMac) -> URL {
        directory.appendingPathComponent("mac-" + mac.id.map { String(format: "%02x", $0) }.joined())
    }

    public func migrate(_ legacy: URL, paired: [PairedMac]) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: legacy.path) else { return }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        if paired.count == 1, let only = paired.first {
            let history = folder(only).appendingPathComponent("history.json")
            if !fm.fileExists(atPath: history.path) {
                try fm.createDirectory(at: folder(only), withIntermediateDirectories: true)
                try fm.moveItem(at: legacy, to: history)
                return
            }
        }
        // Never infer an owner from pairing order. Quarantine once, even if the
        // user subsequently removes all but one Mac.
        try fm.moveItem(at: legacy, to: directory.appendingPathComponent("unassigned-\(UUID()).json"))
    }

    public func save(_ store: ConversationStore, for mac: PairedMac) throws {
        try FileManager.default.createDirectory(at: folder(mac), withIntermediateDirectories: true)
        try JSONEncoder().encode(store.dismissed).write(to: folder(mac).appendingPathComponent("dismissed.json"), options: .atomic)
        try store.save(to: folder(mac).appendingPathComponent("history.json"))
        try store.currentChat.uuidString.write(to: folder(mac).appendingPathComponent("selected"), atomically: true, encoding: .utf8)
    }

    public func load(_ store: ConversationStore, for mac: PairedMac) throws {
        let history = folder(mac).appendingPathComponent("history.json")
        guard FileManager.default.fileExists(atPath: history.path) else { store.clearAll(); return }
        let file = folder(mac).appendingPathComponent("dismissed.json")
        let hidden = FileManager.default.fileExists(atPath: file.path)
            ? try JSONDecoder().decode(Set<UUID>.self, from: Data(contentsOf: file)) : []
        try store.load(from: history)
        store.dismissed = hidden
        if let value = try? String(contentsOf: folder(mac).appendingPathComponent("selected"), encoding: .utf8),
           let id = UUID(uuidString: value), !store.trashed(id) { store.currentChat = id }
        else if store.cards.isEmpty { store.newChat() }
    }

    public func remove(_ mac: PairedMac) throws {
        let path = folder(mac)
        if FileManager.default.fileExists(atPath: path.path) { try FileManager.default.removeItem(at: path) }
    }
}
