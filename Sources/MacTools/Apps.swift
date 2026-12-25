import AppKit
import ApplicationServices

public struct ToolError: Error, CustomStringConvertible, Equatable {
    public var description: String
    public init(_ d: String) { description = d }
}

/// The apps on this Mac.
public enum Apps {
    public static func installed() -> [String: URL] {
        var out: [String: URL] = ["Finder": URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")]
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for dir in ["/System/Applications", "/System/Applications/Utilities", "\(home)/Applications", "/Applications"] {
            for f in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where f.hasSuffix(".app") {
                out[String(f.dropLast(4))] = URL(fileURLWithPath: dir).appendingPathComponent(f)
            }
        }
        if out["Safari"] == nil, let s = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari") { out["Safari"] = s }
        return out
    }

    static func url(_ name: String) throws -> (String, URL) {
        let all = installed()
        guard let found = InstantParser(apps: Array(all.keys)).app(name), let url = all[found] else { throw ToolError("There's no app called \(name) on this Mac.") }
        return (found, url)
    }

    public static func open(_ name: String) async throws -> String {
        let (found, url) = try url(name)
        let c = NSWorkspace.OpenConfiguration()
        c.activates = true
        let launched = try await NSWorkspace.shared.openApplication(at: url, configuration: c)
        guard try await ReadCheck.until(attempts: 15, gap: .milliseconds(100), check: {
            launched.isFinishedLaunching && !launched.isTerminated
        }) else { throw ToolError("Asked \(found) to open, but couldn't verify it started. Check it before retrying.") }
        return found
    }

    static func running(_ name: String) throws -> NSRunningApplication {
        let (found, url) = try url(name)
        guard let id = Bundle(url: url)?.bundleIdentifier, let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first else { throw ToolError("\(found) isn't open.") }
        return app
    }

    public static func quit(_ name: String) throws -> String {
        let app = try running(name)
        guard app.bundleIdentifier != "com.apple.finder", app.terminate() else { throw ToolError("\(name) wouldn't quit.") }
        return app.localizedName ?? name
    }

    public static func openSite(_ url: URL) throws {
        guard ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil else { throw ToolError("That isn't a web address.") }
        guard NSWorkspace.shared.open(url) else { throw ToolError("The browser did not accept that address.") }
    }

    /// For read-only questions the relevant window can be behind the Tether chat.
    /// Never redirect a key press, click or other mutation to that window implicitly.
    public static func contextApp() -> NSRunningApplication? { front(skipTether: true) }

    public static func front() -> NSRunningApplication? { front(skipTether: false) }

    private static func front(skipTether: Bool) -> NSRunningApplication? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in list where (w[kCGWindowLayer as String] as? Int) == 0 {
            if let pid = w[kCGWindowOwnerPID as String] as? pid_t, let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular {
                if skipTether && app.bundleIdentifier == "io.tethermac.helper" { continue }
                return app
            }
        }
        let front = NSWorkspace.shared.frontmostApplication
        return skipTether && front?.bundleIdentifier == "io.tethermac.helper" ? nil : front
    }

    public static var frontId: String? { front()?.bundleIdentifier }

    public static func openFile(_ path: String) throws {
        let full = (path as NSString).expandingTildeInPath
        guard FileManager.default.fileExists(atPath: full) else { throw ToolError("There's no file at \(path).") }
        if case .refuse(let why) = ActionGuard.openFile(full) { throw ToolError(why) }
        guard NSWorkspace.shared.open(URL(fileURLWithPath: full)) else { throw ToolError("No app accepted the document.") }
    }

    /// Spotlight search by words in the name or contents, newest first.
    public static func find(_ words: String, days: Int?) throws -> String {
        let w = words.replacingOccurrences(of: #"["\\*]"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        var q = w.isEmpty ? #"kMDItemContentType != "public.folder""# : #"(kMDItemDisplayName == "*\#(w)*"cd || kMDItemTextContent == "\#(w)*"cd)"#
        if let days { q += " && kMDItemFSContentChangeDate >= $time.today(-\(max(0, min(days, 3650))))" }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let found = try Shell.run("/usr/bin/mdfind", ["-onlyin", home, q], timeout: 10).split(separator: "\n").map(String.init)
            .filter { !$0.contains("/Library/") && !$0.contains("/.") && !$0.contains("/node_modules/") && !$0.contains("/build/") }
        let dated = found.prefix(3000).compactMap { p in (try? FileManager.default.attributesOfItem(atPath: p)[.modificationDate] as? Date).map { (p, $0) } }
            .sorted { $0.1 > $1.1 }.prefix(25)
        guard !dated.isEmpty else { return "Nothing found." }
        return dated.map { "\($0.1.formatted(date: .abbreviated, time: .shortened))  \($0.0.replacingOccurrences(of: home, with: "~"))" }.joined(separator: "\n")
    }
}

public enum Shell {
    /// Runs a fixed program with arguments (never through a shell).
    @discardableResult
    public static func run(_ path: String, _ args: [String], timeout: Double = 10) throws -> String {
        let p = Process(), out = Pipe(), err = Pipe()
        p.executableURL = URL(fileURLWithPath: path); p.arguments = args
        p.standardOutput = out; p.standardError = err; p.standardInput = FileHandle.nullDevice
        try p.run()
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let problem = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit(); killer.cancel()
        guard p.terminationStatus == 0 else { throw ToolError(String(decoding: problem, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Values reach the script as arguments (`item 1 of argv`), so they can never become part of it.
    public static func script(_ s: String, _ args: [String] = [], timeout: Double = 15) throws -> String {
        do { return try run("/usr/bin/osascript", ["-e", s, "--"] + args, timeout: timeout) }
        catch let e as ToolError where e.description.contains("-1743") { throw ToolError("macOS is blocking this. On the Mac, open Tether's Permissions and allow the app.") }
        // No answer at all: usually macOS is still asking whether Tether may control the app.
        catch let e as ToolError where e.description.isEmpty { throw ToolError("The app didn't answer. If your Mac is asking whether Tether may control it, click Allow, then try again.") }
    }
}
