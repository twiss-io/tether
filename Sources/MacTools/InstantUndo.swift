import AppKit
import ApplicationServices

/// One short-lived, local undo. Never send Cmd-Z to the current app or fall
/// back to a model. The initiating Mac/phone must match the original request.
public final class InstantUndo: @unchecked Sendable {
    private struct Entry {
        let owner: Data?
        let at: Date
        let action: @Sendable () throws -> String
    }
    private let lock = NSLock()
    private var entry: Entry?
    public init() {}

    func record(owner: Data?, at: Date = Date(), action: @escaping @Sendable () throws -> String) {
        lock.withLock { entry = Entry(owner: owner, at: at, action: action) }
    }

    public func clear() { lock.withLock { entry = nil } }

    func restore(owner: Data?, at: Date = Date()) throws -> String {
        let saved = lock.withLock { () -> Entry? in
            guard let saved = entry, saved.owner == owner else { return nil }
            entry = nil
            return saved
        }
        guard let saved, (0...600).contains(at.timeIntervalSince(saved.at)) else {
            throw ToolError("No recent volume or window change to undo from this device.")
        }
        try Task.checkCancellation()
        return try saved.action()
    }

    public func run(_ command: InstantCommand, owner: Data?) async throws -> String {
        try Task.checkCancellation()
        if command == .undo { return try restore(owner: owner) }
        clear()
        switch command {
        case .volume(let change):
            let before = try? VolumeState()
            try Task.checkCancellation()
            let result = try Media.volume(change)
            if let before, let after = try? VolumeState(), after != before, !Task.isCancelled {
                record(owner: owner) {
                    guard try VolumeState() == after else { throw ToolError("Volume changed since then. Left it alone.") }
                    _ = try Shell.script("set volume output volume \(before.level) output muted \(before.muted)")
                    return "Restored volume to \(before.level)%\(before.muted ? ", muted" : "")."
                }
            }
            return result
        case .arrange(let places):
            let snapshot = WindowChanges()
            let result = try await Windows.arrange(places, recording: snapshot)
            if !snapshot.items.isEmpty, !Task.isCancelled { record(owner: owner) { try snapshot.restore() } }
            return result
        default: return try await InstantRunner.run(command)
        }
    }

    private struct VolumeState: Equatable {
        let level: Int
        let muted: Bool
        init() throws {
            let fields = try Shell.script("set v to get volume settings\nreturn (output volume of v as text) & \",\" & (output muted of v as text)").split(separator: ",")
            guard fields.count == 2, let n = Int(fields[0]), (0...100).contains(n), let flag = Bool(String(fields[1])) else {
                throw ToolError("Couldn't read the current output volume.")
            }
            level = n
            muted = flag
        }
    }
}

/// AX references identify the actual windows even if focus has since changed.
/// Only written during arrangement. Once published the snapshot is immutable.
final class WindowChanges: @unchecked Sendable {
    var items: [(window: AXUIElement, before: CGRect, after: CGRect)] = []

    func restore() throws -> String {
        try AX.requireTrust()
        for item in items {
            guard AX.frame(item.window) == item.after, AX.get(item.window, "AXFullScreen") as? Bool != true,
                  Windows.areas().contains(where: { $0.intersects(item.before) }) else {
                throw ToolError("The windows or displays changed. Left the layout alone.")
            }
        }
        for item in items.reversed() {
            try Task.checkCancellation()
            AX.set(item.window, frame: item.before)
        }
        guard items.allSatisfy({ AX.frame($0.window) == $0.before }) else {
            throw ToolError("Some windows could not be restored to their original position.")
        }
        return "Restored the previous window positions."
    }
}
