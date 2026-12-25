import Foundation
import MacTools

/// Use explicit named choices, even if general confirmations are switched off.
private func approve(_ question: String, choice: String) async throws {
    let data = try JSONEncoder().encode([choice, "Don't"])
    let reply = await ask("tether.ask", question, String(decoding: data, as: UTF8.self))
    guard reply.allow, reply.reason == choice else {
        throw ToolError("Permission was not given. Stop here and don't try another way.")
    }
}

private func value(_ args: [String: Any], _ key: String, limit: Int = 180) throws -> String {
    let s = try text(args, key)
    guard s.count <= limit, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          s.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
          s.unicodeScalars.allSatisfy({ $0.properties.generalCategory != .format }) else {
        throw ToolError("Use a short, single-line value for \(key).")
    }
    return s
}

private func options(_ choices: [String]) -> [String: Any] { ["type": "string", "enum": choices] }

let personalTools: [Tool] = [
    Tool(name: "file_move", about: "Move or rename one ordinary document in personal folders. Keep its extension. No overwrites. Asks before moving.",
         properties: ["source": str("Full current path"), "destination": str("Full new path, including file name, in an existing folder")],
         required: ["source", "destination"]) { args in
        let source = try value(args, "source"), destination = try value(args, "destination")
        try await approve("Move “\(source)” to “\(destination)”?", choice: "Move file")
        try PersonalFiles().move(source, to: destination)
        return "Moved to \(destination)."
    },
    Tool(name: "file_duplicates", about: "Check a personal folder for duplicate documents by content. One level, up to 500 entries and 128 MiB total, 16 MiB per file. No deletion.",
         properties: ["folder": str("Full folder path, for example ~/Downloads")], required: ["folder"]) { args in
        let folder = try value(args, "folder")
        try await approve("Check “\(folder)” locally and share duplicate file names with the AI?", choice: "Check duplicates")
        return try PersonalFiles().duplicates(in: folder)
    },
    Tool(name: "finder_tag", about: "Add a Finder tag to one ordinary document without removing its other tags.",
         properties: ["path": str("Full path"), "tag": str("Finder tag")], required: ["path", "tag"]) { args in
        let path = try value(args, "path"), tag = try value(args, "tag", limit: 64)
        try await approve("Add the Finder tag “\(tag)” to “\(path)”?", choice: "Add tag")
        try PersonalFiles().addTag(tag, to: path)
        return "Tagged \(path)."
    },
    Tool(name: "reminders_list", about: "Read up to 30 incomplete Apple Reminders, earliest due first. Only when requested.",
         properties: [:], required: []) { _ in
        try await approve("Share up to 30 open reminder titles and due dates with the AI?", choice: "Share reminders")
        return try await PersonalApple.reminders()
    },
    Tool(name: "reminder_add", about: "Create an Apple Reminder in the default list, optionally with a date or timed alarm.",
         properties: ["title": str("Reminder title"), "due": str("Local YYYY-MM-DD or YYYY-MM-DDTHH:mm")], required: ["title"]) { args in
        let title = try value(args, "title")
        let due = try args["due"] == nil ? nil : value(args, "due", limit: 32)
        let when = due.map { " for \($0)" } ?? ""
        try await approve("Add “\(title)”\(when) to your default Reminders list?", choice: "Add reminder")
        return try PersonalApple.addReminder(title, due: due)
    },
    Tool(name: "contacts_find", about: "Only if asked, look up a named Apple contact. Specify one field. Ambiguous matches only show names.",
         properties: ["name": str("Name to find"), "field": options(["name", "phone", "email"])], required: ["name", "field"]) { args in
        let name = try value(args, "name", limit: 80), field = try value(args, "field")
        guard ["name", "phone", "email"].contains(field) else { throw ToolError("Choose a name, phone or email.") }
        try await approve("Look up “\(name)” in Contacts and share the matching name and requested field (\(field)) with the AI?", choice: "Share contact")
        return try PersonalApple.contacts(name: name, field: field)
    },
    Tool(name: "clipboard", about: "Only on explicit request. Tidy whitespace or deduplicate lines locally. Use share_text once for a rewrite, summary or translation. Never for credentials. All actions ask first.",
         properties: ["action": options(["tidy", "unique_lines", "share_text"])], required: ["action"]) { args in
        let action = try value(args, "action")
        guard request != nil, env["TETHER_SOCKET"] != nil else {
            throw ToolError("Clipboard access requires an active Tether request.")
        }
        let generation = await PersonalClipboard.generation
        switch action {
        case "share_text":
            try await approve("Share the current Mac clipboard text with your AI provider? Decline if it contains private information.", choice: "Share clipboard")
        case "tidy", "unique_lines":
            let edit = action == "tidy" ? "extra spaces" : "duplicate lines"
            try await approve("Remove \(edit) locally and replace the clipboard with plain text?", choice: "Update clipboard")
        default: throw ToolError("Unknown clipboard action.")
        }
        return try await PersonalClipboard.perform(action, generation: generation)
    }
]
