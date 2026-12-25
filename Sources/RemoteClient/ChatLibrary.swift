import Foundation
import RemoteCore

extension ConversationStore {
    public var changes: [ChatChange] { edits.values.flatMap { $0.values } }

    public func edit(_ chat: UUID, _ field: ChatChange.Field, _ value: String) {
        let previous = edits[chat]?[field]?.date ?? .distantPast
        let change = ChatChange(chat: chat, field: field, value: value.trimmingCharacters(in: .whitespacesAndNewlines),
                                date: max(Date(), previous.addingTimeInterval(0.001)))
        if mergeChanges([change]) { onEdit?(change) }
    }

    @discardableResult public func mergeChanges(_ updates: [ChatChange]) -> Bool {
        guard !updates.isEmpty else { return false }
        let known = Set(cards.map(Self.chat(of:)))
        let busy = Set(cards.filter(\.isRunning).map(Self.chat(of:)))
        var changed = false
        for change in updates where known.contains(change.chat) && change.valid {
            if change.field == .trash && change.value == "1" && busy.contains(change.chat) { continue }
            if let old = edits[change.chat]?[change.field],
               old.date > change.date || (old.date == change.date && old.id.uuidString >= change.id.uuidString) { continue }
            edits[change.chat, default: [:]][change.field] = change
            changed = true
        }
        if trashed(currentChat) { newChat() }
        return changed
    }

    func trashed(_ id: UUID) -> Bool { edits[id]?[.trash]?.value == "1" }

    public func shareableChats(for phone: Data) -> Set<UUID> {
        let groups = Dictionary(grouping: cards.suffix(400), by: Self.chat(of:))
        return Set(groups.compactMap { id, group in
            guard group.allSatisfy({ $0.backend == .mac && ($0.phoneOwner == phone || ($0.phoneOwner == nil && $0.from == nil)) }),
                  group.contains(where: { !$0.isRunning }) else { return nil }
            return id
        })
    }

    /// Only the text already available to this participant. No session tokens, steps or permissions cross devices.
    public func handoff(_ chat: UUID, for phone: Data?, allowed: Set<Data>) -> String? {
        guard !trashed(chat), phone.map(allowed.contains) ?? true else { return nil }
        let turns = cards.filter { c in
            guard Self.chat(of: c) == chat, c.backend == .mac, c.status == .done,
                  let answer = c.answer, c.text.utf8.count + answer.utf8.count <= 64000 else { return false }
            if let owner = c.phoneOwner { return phone.map { $0 == owner } ?? allowed.contains(owner) }
            return c.from == nil
        }.suffix(6)
        guard let last = turns.last, last.phoneOwner != phone else { return nil }
        return turns.map { "User: " + String($0.text.prefix(500)) + "\nAssistant: " + String(($0.answer ?? "").prefix(800)) }
            .joined(separator: "\n")
    }
}

public enum ChatFolder: String, CaseIterable, Identifiable {
    case inbox = "Chats", archive = "Archived", trash = "Trash"
    public var id: String { rawValue }
    public var symbol: String {
        switch self { case .inbox: "bubble.left.and.bubble.right"; case .archive: "archivebox"; case .trash: "trash" }
    }
}

extension ConversationStore {
    public func listed(in folder: ChatFolder, query: String) -> [Chat] {
        if folder == .trash { return trash.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) } }
        return searchChats(query).filter { $0.isArchived == (folder == .archive) }
    }
}
