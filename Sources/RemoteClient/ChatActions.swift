import SwiftUI

public struct ChatActions: View {
    let store: ConversationStore
    let chat: Chat
    let folder: ChatFolder
    let rename: () -> Void
    public init(store: ConversationStore, chat: Chat, folder: ChatFolder, rename: @escaping () -> Void) {
        self.store = store; self.chat = chat; self.folder = folder; self.rename = rename
    }
    public var body: some View {
        if folder == .trash {
            Button("Restore", systemImage: "arrow.uturn.backward") { store.edit(chat.id, .trash, "0") }
        } else {
            Button("Rename", systemImage: "pencil", action: rename)
            Button(chat.isPinned ? "Unpin" : "Pin", systemImage: chat.isPinned ? "pin.slash" : "pin") {
                store.edit(chat.id, .pin, chat.isPinned ? "0" : "1")
            }
            Button(chat.isArchived ? "Unarchive" : "Archive", systemImage: chat.isArchived ? "tray" : "archivebox") {
                store.edit(chat.id, .archive, chat.isArchived ? "0" : "1")
            }
            Divider()
            Button("Move to Trash", systemImage: "trash", role: .destructive) {
                store.edit(chat.id, .trash, "1")
            }.disabled(chat.isRunning)
        }
    }
}
