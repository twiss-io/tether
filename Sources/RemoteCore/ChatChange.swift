import Foundation

/// Each field has its own version, so an offline rename cannot undo a pin on another device.
public struct ChatChange: Codable, Sendable, Equatable {
    public enum Field: String, Codable, Sendable, CaseIterable { case title, pin, archive, trash }
    public let chat: UUID
    public let field: Field
    public let value: String
    public let date: Date
    public let id: UUID

    public init(chat: UUID, field: Field, value: String, date: Date = Date()) {
        self.chat = chat
        self.field = field
        self.value = value
        self.date = date
        self.id = UUID()
    }

    public var valid: Bool {
        guard date.timeIntervalSinceNow <= 300 else { return false }
        if field == .title {
            return value.count <= 100 && value.utf8.count <= 400 && !value.contains(where: { $0.isNewline })
        }
        return value == "1" || value == "0"
    }
}
