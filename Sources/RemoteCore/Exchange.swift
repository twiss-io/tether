import Foundation

public struct SharedEntry: Codable, Equatable, Sendable, Identifiable {
    public var id: String { name }
    public let name: String
    public let folder: Bool
    public let bytes: Int
    public init(_ name: String, folder: Bool, bytes: Int) {
        self.name = name; self.folder = folder; self.bytes = bytes
    }
}

public enum Exchange: Codable, Sendable, Equatable {
    public static let chunk = 384 * 1024
    public static let limit = 32 * 1024 * 1024
    public static let textLimit = 64 * 1024
    case list([String])
    case download([String], offset: Int)
    case upload([String], offset: Int, total: Int, data: Data)
    case readText
    case writeText(String)
    case cancel
}

public enum ExchangeResult: Codable, Sendable, Equatable {
    case entries(String, [SharedEntry], writable: Bool, truncated: Bool)
    case part(Data, total: Int)
    case received(Int)
    case text(String)
    case success
    case failure(String)
}
