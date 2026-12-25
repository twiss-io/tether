import AppKit
import RemoteCore

public struct SharedAccess: Codable, Equatable, Sendable {
    public var folder: String?
    public var manageRules: Bool?
    public var uploads = false
    public var clipboard = false
    private var device: UInt64?
    private var inode: UInt64?
    public init() {}
    private static func key(_ phone: Data) -> String { "exchange." + phone.base64EncodedString() }
    public static func load(_ phone: Data) -> Self {
        guard let data = UserDefaults.standard.data(forKey: key(phone)) else { return Self() }
        return (try? JSONDecoder().decode(Self.self, from: data)) ?? Self()
    }
    public func save(_ phone: Data) { UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key(phone)) }
    public static func clear(_ phone: Data) { UserDefaults.standard.removeObject(forKey: key(phone)) }
    public mutating func select(_ url: URL?) throws {
        let root = url?.resolvingSymlinksInPath()
        if let root {
            let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw Problem("Unable to open folder.") }
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0 else { throw Problem("Unable to inspect folder.") }
            device = UInt64(UInt32(bitPattern: info.st_dev))
            inode = info.st_ino
        } else { device = nil; inode = nil }
        folder = root?.path
        uploads = false
    }

    @MainActor static func clipboard(_ request: Exchange, phone: Data) -> ExchangeResult {
        guard load(phone).clipboard else { return .failure("Enable clipboard access in Phones & Folders on your Mac.") }
        let board = NSPasteboard.general
        switch request {
        case .readText:
            guard !(board.types ?? []).contains(where: { $0.rawValue == "org.nspasteboard.ConcealedType" }),
                  let text = board.string(forType: .string), text.utf8.count <= Exchange.textLimit else {
                return .failure("Copy plain text under 64 KB on your Mac first.")
            }
            return .text(text)
        case .writeText(let text) where text.utf8.count <= Exchange.textLimit:
            board.clearContents()
            return board.setString(text, forType: .string) ? .success : .failure("Couldn’t update clipboard.")
        default: return .failure("Only plain text up to 64 KB is supported.")
        }
    }

    // Keep directory descriptors open during traversal. Never follow a link supplied in a path.
    fileprivate func directory(_ parts: [String]) throws -> Int32 {
        guard let folder else { throw Problem("Choose a shared folder in Phones & Folders on your Mac.") }
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var fd = open(folder, flags)
        var info = stat()
        guard fd >= 0, fstat(fd, &info) == 0, inode == info.st_ino, device == UInt64(UInt32(bitPattern: info.st_dev)) else {
            if fd >= 0 { close(fd) }
            throw Problem("Folder unavailable. Choose it again on the Mac.")
        }
        for part in parts {
            let next = openat(fd, part, flags)
            close(fd)
            guard next >= 0 else { throw Problem("Can’t open this folder.") }
            fd = next
        }
        return fd
    }
}

private struct Problem: Error {
    let reason: String
    init(_ reason: String) { self.reason = reason }
}

struct FileExchange {
    private struct Transfer {
        let session: UUID, token: UUID, access: SharedAccess, path: [String], total: Int, upload: Bool
        var bytes: Data
    }
    private var current: Transfer?

    mutating func handle(_ request: Exchange, phone: Data, session: UUID, token: UUID) -> ExchangeResult {
        let access = SharedAccess.load(phone)
        if current?.session != session || current?.token != token || current?.access != access { current = nil }
        do {
            switch request {
            case .cancel: current = nil; return .success
            case .list(let parts):
                try validate(parts)
                let fd = try access.directory(parts)
                guard let dir = fdopendir(fd) else { close(fd); throw Problem("Can’t list this folder.") }
                defer { closedir(dir) }
                var items: [SharedEntry] = []
                while let entry = readdir(dir) {
                    let name = withUnsafePointer(to: &entry.pointee.d_name) {
                        String(cString: UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self))
                    }
                    var info = stat()
                    guard !name.hasPrefix("."), fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
                    let kind = info.st_mode & S_IFMT
                    guard kind == S_IFDIR || (kind == S_IFREG && info.st_nlink == 1) else { continue }
                    items.append(.init(name, folder: kind == S_IFDIR, bytes: Int(info.st_size)))
                    if items.count > 1000 { break }
                }
                return .entries((access.folder! as NSString).lastPathComponent, Array(items.prefix(1000)), writable: access.uploads, truncated: items.count > 1000)
            case let .download(path, offset):
                try validate(path)
                guard let name = path.last else { throw Problem("Choose a file.") }
                if offset == 0 {
                    let fd = try access.directory(Array(path.dropLast()))
                    defer { close(fd) }
                    let file = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                    guard file >= 0 else { throw Problem("Can’t open this file.") }
                    let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
                    defer { try? handle.close() }
                    var info = stat()
                    guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                          info.st_size <= Exchange.limit else { throw Problem("Choose a regular file up to 32 MB.") }
                    let bytes = try handle.read(upToCount: Exchange.limit + 1) ?? Data()
                    guard bytes.count == info.st_size else { throw Problem("File changed. Try again.") }
                    current = Transfer(session: session, token: token, access: access, path: path, total: bytes.count, upload: false, bytes: bytes)
                }
                guard let t = current, !t.upload, path == t.path, offset >= 0, offset <= t.total else { throw Problem("Restart the download.") }
                let end = min(offset + Exchange.chunk, t.total)
                if end == t.total { current = nil }
                return .part(t.bytes.subdata(in: offset..<end), total: t.total)
            case let .upload(path, offset, total, data):
                try validate(path)
                guard access.uploads, let name = path.last, (0...Exchange.limit).contains(total), offset >= 0,
                      data.count <= Exchange.chunk, offset <= total - data.count else { throw Problem("Check upload permission and the 32 MB limit.") }
                if offset == 0 {
                    current = Transfer(session: session, token: token, access: access, path: path, total: total, upload: true, bytes: Data())
                }
                guard current?.upload == true, current?.path == path, current?.total == total,
                      current?.bytes.count == offset else { throw Problem("Restart the upload.") }
                current?.bytes.append(data)
                let count = offset + data.count
                guard count == total else { return .received(count) }
                defer { current = nil }
                let fd = try access.directory(Array(path.dropLast()))
                defer { close(fd) }
                let tmp = ".tether-" + UUID().uuidString
                let file = openat(fd, tmp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
                guard file >= 0 else { throw Problem("Can’t write to this folder.") }
                defer { unlinkat(fd, tmp, 0) }
                let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
                try handle.write(contentsOf: current!.bytes)
                try handle.close()
                guard renameatx_np(fd, tmp, fd, name, UInt32(RENAME_EXCL)) == 0 else {
                    throw Problem("Couldn’t save. Check for an existing file with the same name.")
                }
                return .received(count)
            default: throw Problem("Unsupported request.")
            }
        } catch {
            current = nil
            return .failure((error as? Problem)?.reason ?? "Couldn’t transfer this file.")
        }
    }

    private func validate(_ parts: [String]) throws {
        guard parts.count <= 64, parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && !$0.contains("/") && !$0.contains("\0") && $0.utf8.count <= 255 }) else {
            throw Problem("Invalid or hidden path.")
        }
    }
}
