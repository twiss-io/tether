import Foundation

public struct PairedDevice: Codable, Equatable, Sendable {
    public var name: String
    public var publicKey: Data
    public var pairedAt: Date
    public init(name: String, publicKey: Data, pairedAt: Date) { self.name = name; self.publicKey = publicKey; self.pairedAt = pairedAt }
}

/// Small JSON-file list, written atomically with owner-only permissions.
final class JSONFile<T: Codable>: @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()
    init(url: URL) { self.url = url }
    func load() -> [T] {
        lock.withLock { (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([T].self, from: $0) } ?? [] }
    }
    func save(_ items: [T]) throws {
        try lock.withLock {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(items).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }
}

public final class PairedDeviceStore: @unchecked Sendable {
    private let file: JSONFile<PairedDevice>
    public init(url: URL) { file = JSONFile(url: url) }
    public func all() -> [PairedDevice] { file.load() }
    public func add(_ d: PairedDevice) throws { try file.save(all().filter { $0.publicKey != d.publicKey } + [d]) }
    public func remove(publicKey: Data) throws { try file.save(all().filter { $0.publicKey != publicKey }) }
    public func contains(publicKey: Data) -> Bool { all().contains { $0.publicKey == publicKey } }
    public func name(for publicKey: Data) -> String? { all().first { $0.publicKey == publicKey }?.name }
}

/// Folders the Mac user lets the phone run coding agents in, stored as real (symlink-resolved) paths.
public final class FolderAllowlist: @unchecked Sendable {
    public enum Failure: Error { case notAFolder }
    private let file: JSONFile<String>
    public init(url: URL) { file = JSONFile(url: url) }

    static func canonical(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    public var paths: [String] { file.load() }

    public func add(_ path: String) throws {
        var isDir: ObjCBool = false
        let p = Self.canonical(path)
        guard FileManager.default.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue else { throw Failure.notAFolder }
        try file.save(paths.filter { $0 != p } + [p])
    }

    public func remove(_ path: String) throws {
        let p = Self.canonical(path)
        try file.save(paths.filter { $0 != p && $0 != path })
    }

    /// The stored folder this path refers to, only if that folder still resolves to itself (not swapped for a symlink).
    public func match(_ path: String) -> String? {
        let wanted = Self.canonical(path)
        guard let stored = paths.first(where: { $0 == wanted }) else { return nil }
        var isDir: ObjCBool = false
        guard Self.canonical(stored) == stored, FileManager.default.fileExists(atPath: stored, isDirectory: &isDir), isDir.boolValue else { return nil }
        return stored
    }

    public func contains(_ path: String) -> Bool { match(path) != nil }
}
