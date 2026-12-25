import Foundation

/// Where the helper keeps its state: ~/Library/Application Support/Tether
public enum HelperPaths {
    public static var support: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Tether")
    }
    /// In the per-user temporary folder (mode 0700), so no other user can create or reach it.
    public static var hookSocket: URL { URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("tether-hook.sock") }
    public static var macSocket: URL { URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("tether-mac.sock") }
    /// An empty folder Claude runs in for everyday requests, so it starts with nothing around it.
    public static var workspace: URL { support.appendingPathComponent("Workspace") }
    public static var memory: URL { support.appendingPathComponent("memory.json") }
    public static var routines: URL { support.appendingPathComponent("routines.json") }
    public static var history: URL { support.appendingPathComponent("history.json") }
    public static var usage: URL { support.appendingPathComponent("usage.json") }
    public static var pairedDevices: URL { support.appendingPathComponent("paired-devices.json") }
    public static var folders: URL { support.appendingPathComponent("folders.json") }
}
