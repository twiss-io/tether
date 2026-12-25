import Foundation

/// Sent by `remote-hook` to the helper over a Unix socket, one JSON line each way.
public struct HookQuestion: Codable, Sendable, Equatable {
    public var requestId: UUID
    public var toolName: String
    /// One line (≤ 120 characters) for the step list.
    public var summary: String
    /// Everything the user needs to decide: full command, absolute path and change, or the raw input.
    public var detail: String
    /// The tool's raw input as JSON, for rules that need more than the words.
    public var input: String?
    public init(requestId: UUID, toolName: String, summary: String, detail: String, input: String? = nil) {
        self.requestId = requestId; self.toolName = toolName; self.summary = summary; self.detail = detail; self.input = input
    }
}

public struct HookAnswer: Codable, Sendable, Equatable {
    public var allow: Bool
    /// Told to the agent: why not, or what was chosen.
    public var reason: String?
    public init(allow: Bool, reason: String? = nil) { self.allow = allow; self.reason = reason }
}

public enum HookReview: Equatable, Sendable {
    case allow(String)
    case ask(summary: String, detail: String)
    case deny(String)
}

public enum HookPolicy {
    /// Tools that never touch files or the network: always allowed.
    static let harmless: Set<String> = ["TodoWrite", "ToolSearch"]
    /// Tools that only read: allowed without asking when they provably stay inside the chosen folder.
    static let readers: Set<String> = ["Read", "Glob", "Grep", "LS"]
    public static let maxDetail = 8000

    public static func isReadOnly(_ tool: String) -> Bool { readers.contains(tool) || harmless.contains(tool) }

    /// Decides one tool call. `folder` is the project folder the phone chose (the boundary);
    /// `cwd` is Claude Code's working directory, used only to resolve relative paths.
    public static func review(tool: String, input: [String: Any], cwd: String, folder: String?) -> HookReview {
        if harmless.contains(tool) { return .allow("Harmless tool.") }
        if readers.contains(tool), let folder, readStaysInside(tool: tool, input: input, cwd: cwd, folder: folder) {
            return .allow("Reads inside the project folder.")
        }
        if ["Write", "Edit", "MultiEdit", "NotebookEdit"].contains(tool) {
            let raw = input["file_path"] as? String ?? input["notebook_path"] as? String ?? ""
            guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !raw.contains("\0") else {
                return .deny("This edit has no usable file path. Do not try another way.")
            }
            let expanded = (raw.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
            guard !expanded.split(separator: "/").contains(".."), resolve(expanded, cwd: cwd) != nil else {
                return .deny("Couldn't work out where this edit would land. Do not try another way.")
            }
        }
        let detail = fullDetail(tool: tool, input: input, cwd: cwd, folder: folder)
        guard detail.count <= maxDetail else { return .deny("This request is too large to review on a phone. Do not try another way.") }
        return .ask(summary: summary(tool: tool, input: input), detail: detail)
    }

    /// True only when every path the read could touch is inside `folder` and not a secret.
    static func readStaysInside(tool: String, input: [String: Any], cwd: String, folder: String) -> Bool {
        guard let root = resolve(folder, cwd: "/"), root != "/",
              root != resolve(NSHomeDirectory(), cwd: "/") else { return false }
        func inside(_ raw: String, mustExist: Bool) -> Bool {
            let p = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard p == raw, !p.isEmpty, !p.hasPrefix("~"), !p.split(separator: "/").contains(".."),
                  p.unicodeScalars.allSatisfy(\.isASCII) else { return false }   // non-ASCII: ask rather than guess the disk's folding
            let absolute = p.hasPrefix("/") ? p : (cwd as NSString).appendingPathComponent(p)
            if mustExist && !FileManager.default.fileExists(atPath: absolute) { return false }
            guard let r = resolve(absolute, cwd: cwd) else { return false }
            return (r == root || r.hasPrefix(root + "/")) && !isSecret(r)
        }
        func safePattern(_ pattern: String?) -> Bool {
            guard let pattern else { return true }
            return !pattern.hasPrefix("/") && !pattern.hasPrefix("~") && !pattern.contains("..")
        }
        switch tool {
        case "Read":
            guard let f = input["file_path"] as? String else { return false }
            return inside(f, mustExist: true)
        case "LS":
            return inside(input["path"] as? String ?? cwd, mustExist: true)
        case "Glob":
            return inside(input["path"] as? String ?? cwd, mustExist: true) && safePattern(input["pattern"] as? String)
        case "Grep":
            // Only a single ordinary file: a folder-wide search could probe secrets one match at a time.
            guard let path = input["path"] as? String, inside(path, mustExist: true) else { return false }
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: path.hasPrefix("/") ? path : (cwd as NSString).appendingPathComponent(path), isDirectory: &isDir)
            return !isDir.boolValue
        default:
            return false
        }
    }

    /// A short line describing what the tool will do (≤ 120 characters).
    public static func summary(tool: String, input: [String: Any]) -> String {
        let s: String
        if let c = input["command"] as? String { s = c }
        else if let p = input["file_path"] as? String ?? input["notebook_path"] as? String { s = (p as NSString).lastPathComponent }
        else if let u = input["url"] as? String { s = u }
        else if let q = input["query"] as? String ?? input["pattern"] as? String { s = q }
        else { s = json(input, pretty: false) }
        let flat = s.split(whereSeparator: \.isNewline).joined(separator: " ")
        return flat.count > 120 ? String(flat.prefix(119)) + "…" : flat
    }

    /// Everything the user needs to decide, with every input field shown.
    static func fullDetail(tool: String, input: [String: Any], cwd: String, folder: String?) -> String {
        func abs(_ p: String) -> String { p.hasPrefix("/") ? p : (cwd as NSString).appendingPathComponent(p) }
        /// The real destination (symlinks and .. resolved) plus warnings, as Claude would write it.
        func destination(_ raw: String) -> String {
            let expanded = (raw.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
            let literal = (abs(expanded) as NSString).standardizingPath
            let real = resolve(abs(expanded), cwd: cwd) ?? literal
            var lines = ["File: \(real)"]
            let root = folder.flatMap { resolve($0, cwd: "/") }
            let insideRoot = root.map { real == $0 || real.hasPrefix($0 + "/") } ?? false
            // A link inside the project folder: the literal path names one place, the write lands in another.
            if let folder, let root, literal.hasPrefix(folder + "/") {
                let expected = root + String(literal.dropFirst(folder.count))
                if expected != real { lines.append("⚠️ Path goes through a link: \(raw)") }
            }
            if !insideRoot { lines.append("⚠️ Outside the project folder") }
            if isSecret(real) { lines.append("⚠️ Looks like a secrets file") }
            return lines.joined(separator: "\n")
        }
        var shown: Set<String> = []
        var body: String
        switch tool {
        case "Bash":
            body = input["command"] as? String ?? ""
            shown = ["command"]
        case "Edit":
            body = "\(destination(input["file_path"] as? String ?? ""))\n\nReplace:\n\(input["old_string"] as? String ?? "")\n\nWith:\n\(input["new_string"] as? String ?? "")"
            shown = ["file_path", "old_string", "new_string"]
        case "Write":
            body = "\(destination(input["file_path"] as? String ?? ""))\n\n\(input["content"] as? String ?? "")"
            shown = ["file_path", "content"]
        case "MultiEdit":
            body = destination(input["file_path"] as? String ?? "")
            shown = ["file_path"]
        case "NotebookEdit":
            body = destination(input["notebook_path"] as? String ?? "")
            shown = ["notebook_path"]
        default:
            body = "Tool: \(tool)"
            if let p = input["file_path"] as? String ?? input["path"] as? String ?? input["notebook_path"] as? String {
                body += "\nPath: \(abs(p))"
            }
        }
        let rest = input.filter { !shown.contains($0.key) }
        if !rest.isEmpty { body += "\n\n" + json(rest, pretty: true) }
        if input["dangerouslyDisableSandbox"] as? Bool == true {
            body = "⚠️ Runs outside the sandbox.\n\n" + body
        }
        return body
    }

    static func json(_ input: [String: Any], pretty: Bool) -> String {
        let opts: JSONSerialization.WritingOptions = pretty ? [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
        let data = (try? JSONSerialization.data(withJSONObject: input, options: opts)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// Resolves a path the way the kernel would: one component at a time from the root, following every
    /// link (including dangling ones and links whose targets contain ..). Missing components are kept as-is.
    /// Nil when it can't be resolved exactly (link loops, unreadable links).
    public static func resolve(_ path: String, cwd: String) -> String? {
        let absolute = path.hasPrefix("/") ? path : (cwd as NSString).appendingPathComponent(path)
        var pending = absolute.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var parts: [String] = []          // resolved components so far
        var followed = 0
        var missing = false              // once a component doesn't exist, nothing below it can be a link
        while !pending.isEmpty {
            let c = pending.removeFirst()
            if c == "." || c.isEmpty { continue }
            if c == ".." {
                if missing { return nil }   // can't know what .. means below a folder that doesn't exist yet
                if !parts.isEmpty { parts.removeLast() }
                continue
            }
            let candidate = "/" + (parts + [c]).joined(separator: "/")
            if !missing {
                var st = stat()
                if lstat(candidate, &st) == 0 {
                    if (st.st_mode & S_IFMT) == S_IFLNK {
                        followed += 1
                        guard followed <= 32, let target = try? FileManager.default.destinationOfSymbolicLink(atPath: candidate) else { return nil }
                        let targetParts = target.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
                        if target.hasPrefix("/") { parts = [] }
                        pending = targetParts + pending
                        continue
                    }
                } else {
                    missing = true
                }
            }
            parts.append(c)
        }
        return "/" + parts.joined(separator: "/")
    }

    /// Case-insensitive, because macOS file names usually are (.SSH is .ssh).
    public static func isSecret(_ path: String) -> Bool {
        let folded = path.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        let parts = folded.lowercased().split(separator: "/").map(String.init)
        let secretDirs: Set<String> = [".ssh", ".aws", ".gnupg", "keychains", ".kube", ".docker"]
        if parts.contains(where: secretDirs.contains) { return true }
        let name = parts.last ?? ""
        return name.hasPrefix(".env") || name.hasPrefix("id_rsa") || name.hasPrefix("id_ed25519") || name == ".netrc"
            || name.hasSuffix(".pem") || name.hasSuffix(".key") || name.contains("credential") || name.contains("secret")
    }
}

/// What `remote-hook` does: decide a Claude Code PreToolUse event, asking the helper when needed.
/// No helper, no answer in time, or anything malformed means deny.
public enum HookClient {
    /// Longer than the phone question's own timeout (110 s), so a last-second Allow still gets through.
    public static let defaultTimeout: TimeInterval = 115

    /// `folder` is the project folder the phone chose (from TETHER_FOLDER); reads outside it ask.
    public static func decide(event: Data, folder: String?, socketPath: String?, requestId: String?, timeout: TimeInterval) -> Data {
        guard let j = try? JSONSerialization.jsonObject(with: event) as? [String: Any], let tool = j["tool_name"] as? String else {
            return output(allow: false, reason: "Tether couldn't read this tool request.")
        }
        let cwd = j["cwd"] as? String ?? FileManager.default.currentDirectoryPath
        switch HookPolicy.review(tool: tool, input: j["tool_input"] as? [String: Any] ?? [:], cwd: cwd, folder: folder) {
        case .allow(let why): return output(allow: true, reason: why)
        case .deny(let why): return output(allow: false, reason: why)
        case .ask(let summary, let detail):
            guard let socketPath, let requestId, let rid = UUID(uuidString: requestId) else {
                return output(allow: false, reason: "Tether isn't connected, so this needs approval it can't get.")
            }
            let q = HookQuestion(requestId: rid, toolName: tool, summary: summary, detail: detail,
                                 input: (j["tool_input"] as? [String: Any]).map { HookPolicy.json($0, pretty: false) })
            guard let answer = ask(q, socketPath: socketPath, timeout: timeout) else {
                return output(allow: false, reason: "No approval from the phone in time. Do not try another way.")
            }
            return answer.allow ? output(allow: true, reason: answer.reason ?? "Approved on the phone.")
                                : output(allow: false, reason: answer.reason ?? "The user said no on their phone. Do not try another way.")
        }
    }

    static func output(allow: Bool, reason: String) -> Data {
        let o: [String: Any] = ["hookSpecificOutput": ["hookEventName": "PreToolUse",
                                                       "permissionDecision": allow ? "allow" : "deny",
                                                       "permissionDecisionReason": reason]]
        return (try? JSONSerialization.data(withJSONObject: o)) ?? Data()
    }

    public static func ask(_ q: HookQuestion, socketPath: String, timeout: TimeInterval) -> HookAnswer? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        guard UnixSocket.connect(fd, path: socketPath), UnixSocket.peerIsSameUser(fd), var line = try? JSONEncoder().encode(q) else { return nil }
        line.append(10)
        guard UnixSocket.writeAll(fd, line), let reply = UnixSocket.readLine(fd) else { return nil }
        return try? JSONDecoder().decode(HookAnswer.self, from: reply)
    }
}

public enum UnixSocket {
    static func address(_ path: String) -> sockaddr_un? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, b) in bytes.enumerated() { buf[i] = b }
            buf[bytes.count] = 0
        }
        return addr
    }

    public static func connect(_ fd: Int32, path: String) -> Bool {
        guard var addr = address(path) else { return false }
        return withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        } == 0
    }

    public static func bind(_ fd: Int32, path: String) -> Bool {
        guard var addr = address(path) else { return false }
        return withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        } == 0
    }

    /// The process on the other end runs as this user (no one else can answer approvals).
    public static func peerIsSameUser(_ fd: Int32) -> Bool {
        var uid: uid_t = 0, gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 && uid == getuid()
    }

    public static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { buf in
            var off = 0
            while off < buf.count {
                let n = write(fd, buf.baseAddress! + off, buf.count - off)
                if n <= 0 { return false }
                off += n
            }
            return true
        }
    }

    /// Reads up to the first newline (max 64 KB). Nil on timeout, close or error.
    public static func readLine(_ fd: Int32) -> Data? {
        var out = Data(), byte: UInt8 = 0
        while out.count < 65536 {
            let n = read(fd, &byte, 1)
            if n <= 0 { return nil }
            if byte == 10 { return out }
            out.append(byte)
        }
        return nil
    }
}
