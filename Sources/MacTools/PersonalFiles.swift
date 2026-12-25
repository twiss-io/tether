import Foundation
import CryptoKit
import Darwin

/// Only ordinary documents in personal folders. No scripts, packages, directory
/// moves, implicit directory creation, or replacement of existing files.
public struct PersonalFiles: Sendable {
    private let home: URL
    public init() { home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath() }
    init(home: URL) { self.home = home }

    private static let folders = ["Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music"]
    private static let formats: Set<String> = [
        "pdf", "txt", "md", "rtf", "doc", "docx", "xlsx", "csv", "tsv", "pptx", "pages", "numbers", "key",
        "png", "jpg", "jpeg", "heic", "tif", "tiff", "webp", "gif", "wav", "mp3", "aac", "m4a", "mp4", "mov"
    ]

    static func displaySafe(_ text: String) -> Bool {
        !text.isEmpty && text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
            && text.unicodeScalars.allSatisfy { $0.properties.generalCategory != .format }
    }

    private func location(_ path: String, folder: Bool = false) throws -> URL {
        let raw = path.hasPrefix("~/") ? home.path + String(path.dropFirst()) : path
        guard raw.hasPrefix(home.path + "/"), Self.displaySafe(raw), raw.utf8.count <= 800 else {
            throw ToolError("Use a full path in a personal folder.")
        }
        let parts = raw.dropFirst(home.path.count + 1).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard let first = parts.first, Self.folders.contains(first),
              parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && !$0.contains(":") }),
              (folder || parts.count >= 2) else { throw ToolError("Only visible files in personal folders are supported.") }
        let url = URL(fileURLWithPath: raw, isDirectory: folder)
        let parent = folder ? url : url.deletingLastPathComponent()
        // Foundation normalizes /private/var to /var, itself a symlink.
        // Ask the kernel to validate every path component instead.
        let fd = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY)
        defer { if fd >= 0 { close(fd) } }
        guard fd >= 0, folder || Self.formats.contains(url.pathExtension.lowercased()) else {
            throw ToolError("Use an ordinary document and a folder without aliases or symbolic links.")
        }
        var current = home
        for part in parts.prefix(folder ? parts.count : parts.count - 1) {
            current.appendPathComponent(part, isDirectory: true)
            let values = try current.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isHiddenKey])
            guard values.isDirectory == true, values.isPackage != true, values.isHidden != true else {
                throw ToolError("Use an existing visible folder outside application packages.")
            }
        }
        return url
    }

    private func document(_ path: String) throws -> (URL, Int64) {
        let url = try location(path)
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_mode & 0o111 == 0, info.st_uid == getuid(),
              try url.resourceValues(forKeys: [.isHiddenKey]).isHidden != true else {
            throw ToolError("Choose an ordinary, visible document that you own.")
        }
        return (url, info.st_size)
    }

    public func move(_ source: String, to destination: String) throws {
        let (from, _) = try document(source)
        let to = try location(destination)
        guard from.pathExtension.lowercased() == to.pathExtension.lowercased() else {
            throw ToolError("Keep the original file extension.")
        }
        let a = open(from.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY)
        let b = open(to.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY)
        defer { if a >= 0 { close(a) }; if b >= 0 { close(b) } }
        guard a >= 0, b >= 0,
              renameatx_np(a, from.lastPathComponent, b, to.lastPathComponent, UInt32(RENAME_EXCL)) == 0 else {
            throw ToolError("Couldn't move the file. Check the folders, permissions and whether the destination already exists.")
        }
    }

    public func addTag(_ label: String, to path: String) throws {
        guard Self.displaySafe(label), label.count <= 64 else { throw ToolError("Use a short Finder tag.") }
        var url = try document(path).0
        var values = try url.resourceValues(forKeys: [.tagNamesKey])
        var tags = values.tagNames ?? []
        guard !tags.contains(label) else { return }
        tags.append(label)
        values.tagNames = tags
        try url.setResourceValues(values)
    }

    /// Scan one level only and bound memory, I/O and tool output. Nothing is deleted.
    public func duplicates(in folder: String) throws -> String {
        let dir = try location(folder, folder: true)
        let urls = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isRegularFileKey], options: .skipsHiddenFiles)
        var budget: Int64 = 128 * 1_024 * 1_024
        var groups = [Data: [String]]()
        var checked = 0
        for url in urls.sorted(by: { $0.path < $1.path }).prefix(500) {
            try Task.checkCancellation()
            guard let (_, size) = try? document(url.path), size > 0, size <= min(budget, 16 * 1_024 * 1_024) else { continue }
            let fd = open(url.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK)
            guard fd >= 0 else { continue }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? file.close() }
            budget -= size
            guard let data = try? file.read(upToCount: Int(size + 1)), data.count == size else { continue }
            groups[Data(SHA256.hash(data: data)), default: []].append(url.lastPathComponent)
            checked += 1
        }
        let matches = groups.values.filter { $0.count > 1 }.sorted { $0[0] < $1[0] }
        let summary = "Checked \(checked) of \(urls.count) visible entries. Found \(matches.count) groups with matching content. Nothing was deleted."
        return ([summary] + matches.prefix(20).map { $0.prefix(10).joined(separator: " • ") }).joined(separator: "\n")
    }
}
