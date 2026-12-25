import Foundation
import RemoteCore
import MacTools

/// Where Freefall is: the helper inside the Freefall app, or a `freefall` command someone installed themselves.
public enum FreefallInstall {
    public struct Command: Sendable, Equatable { public var executable: URL, arguments: [String] }

    static let apps = ["/Applications/Freefall.app", NSHomeDirectory() + "/Applications/Freefall.app"]

    public static func find() -> Command? {
        for app in apps {
            // Freefall's own way of starting it: isolated from any other Python on the Mac, and never writing into the app.
            let python = URL(fileURLWithPath: app + "/Contents/Resources/brain/python/bin/python3")
            if FileManager.default.isExecutableFile(atPath: python.path) { return Command(executable: python, arguments: ["-I", "-B", "-u", "-m", "freefall"]) }
        }
        return ToolLocator.find("freefall").map { Command(executable: $0, arguments: []) }
    }
}

/// Gives Freefall a task through its MCP server (`freefall mcp`) and follows it to the end.
/// Freefall does the seeing and clicking itself, in Background mode, with its own safety rules.
final class FreefallLink: @unchecked Sendable {
    private let command: FreefallInstall.Command, environment: [String: String], mode: String?
    private let lock = NSLock()
    private var process: Process?, input: FileHandle?, next = 1, stopped = false
    static let longest: TimeInterval = 600

    /// `mode`: nil uses whatever the Freefall app is set to (Background unless changed); "dry-run" only plans (for testing).
    init(executable: URL, arguments: [String] = [], environment: [String: String], mode: String? = nil) {
        command = .init(executable: executable, arguments: arguments); self.environment = environment; self.mode = mode
    }

    func run(_ text: String, step: @escaping @Sendable (String) -> Void) async -> (String, RequestStatus) {
        let p = Process(), inPipe = Pipe(), outPipe = Pipe()
        p.executableURL = command.executable; p.arguments = command.arguments + ["mcp"]; p.environment = environment
        p.standardInput = inPipe; p.standardOutput = outPipe; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return ("Couldn't start Freefall: \(error.localizedDescription)", .failed) }
        lock.withLock { process = p; input = inPipe.fileHandleForWriting }
        // Unless it finished or stopped by itself, Freefall is told to stop: it never carries on with nobody watching.
        var underway = false
        defer { stop(quietly: !underway) }
        var lines = outPipe.fileHandleForReading.bytes.lines.makeAsyncIterator()
        func call(_ method: String, _ params: [String: Any]) async throws -> [String: Any] {
            let id = lock.withLock { () -> Int in next += 1; return next }
            try send(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
            while let line = try await lines.next() {
                guard let m = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], m["id"] as? Int == id else { continue }
                if let e = m["error"] as? [String: Any] { throw ToolError(e["message"] as? String ?? "Freefall said no.") }
                return m["result"] as? [String: Any] ?? [:]
            }
            throw ToolError("Freefall stopped.")
        }
        func tool(_ name: String, _ args: [String: Any]) async throws -> [String: Any] {
            let r = try await call("tools/call", ["name": name, "arguments": args])
            if let s = r["structuredContent"] as? [String: Any] { return (s["result"] as? [String: Any]) ?? s }
            let text = (r["content"] as? [[String: Any]])?.first?["text"] as? String ?? ""
            if r["isError"] as? Bool == true { throw ToolError(text.isEmpty ? "Freefall said no." : text) }
            return (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:]
        }
        do {
            _ = try await call("initialize", ["protocolVersion": "2025-06-18", "capabilities": [String: Any](), "clientInfo": ["name": "tether", "version": "1.0"]])
            try send(["jsonrpc": "2.0", "method": "notifications/initialized"])
            let started = try await tool("freefall_run_task", mode.map { ["text": text, "mode": $0] } ?? ["text": text])
            underway = true
            guard let id = (started["task_id"] as? NSNumber)?.intValue else { return ("Freefall didn't take the task.", .failed) }
            var said = 0
            let end = Date().addingTimeInterval(Self.longest)
            while Date() < end {
                if lock.withLock({ stopped }) { return ("Cancelled", .cancelled) }
                let s = try await tool("freefall_task_status", ["id": id])
                let notes = (s["notes"] as? [Any] ?? []).map { ($0 as? String) ?? (($0 as? [String: Any])?["text"] as? String) ?? "" }.filter { !$0.isEmpty }
                for n in notes.dropFirst(said) { step(String(n.prefix(200))) }
                said = max(said, notes.count)
                let last = notes.last ?? "Done."
                switch s["outcome"] as? String {
                case "completed": underway = false; return (last, .done)
                case "needs_input": underway = false; return ("Freefall needs you: \(last)", .done)
                case "stopped": underway = false; return ("Freefall stopped: \(last)", .failed)
                default: try await Task.sleep(for: .milliseconds(400))
                }
            }
            _ = try? await tool("freefall_stop", [:])
            return ("Freefall took too long, so it was stopped.", .failed)
        } catch {
            if lock.withLock({ stopped }) { return ("Cancelled", .cancelled) }
            // Freefall's own app does its clicking; its helper alone can only plan.
            if "\(error)".contains("mode unavailable") { return ("Open the Freefall app on your Mac first. It does Freefall's clicking.", .failed) }
            return ("Freefall couldn't do it: \(error)", .failed)
        }
    }

    private func send(_ o: [String: Any]) throws {
        var d = try JSONSerialization.data(withJSONObject: o); d.append(10)
        guard let h = lock.withLock({ input }) else { throw ToolError("Freefall stopped.") }
        try h.write(contentsOf: d)
    }

    /// Stops the task in Freefall, then Freefall's helper.
    func stop(quietly: Bool = false) {
        let (p, h): (Process?, FileHandle?) = lock.withLock {
            if !quietly { stopped = true }
            defer { process = nil; input = nil }
            return (process, input)
        }
        guard let p else { return }
        if !quietly, let h, let d = try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 999_999, "method": "tools/call", "params": ["name": "freefall_stop", "arguments": [String: Any]()]]) {
            try? h.write(contentsOf: d + Data([10]))
            Thread.sleep(forTimeInterval: 0.3)
        }
        try? h?.close()
        if p.isRunning { p.terminate() }
    }
}
