import AppKit

public enum Media {
    /// Spotify if it's open (or installed and Music isn't open), else Music.
    static func player() -> String {
        func open(_ id: String) -> Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty }
        if open("com.spotify.client") { return "Spotify" }
        if open("com.apple.Music") { return "Music" }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.spotify.client") != nil ? "Spotify" : "Music"
    }

    public static func control(_ m: InstantCommand.Media) throws -> String {
        let p = player()
        let verb = switch m { case .play: "play"; case .pause: "pause"; case .next: "next track"; case .previous: "previous track" }
        _ = try Shell.script("tell application \"\(p)\" to \(verb)")
        if m == .pause { return "Paused." }
        usleep(700_000)
        return (try? nowPlaying()) ?? "Done."
    }

    public static func nowPlaying() throws -> String {
        let p = player()
        guard NSRunningApplication.runningApplications(withBundleIdentifier: p == "Spotify" ? "com.spotify.client" : "com.apple.Music").isEmpty == false else { return "Nothing is playing." }
        return try Shell.script("tell application \"\(p)\"\nif player state is playing then\nreturn \"Playing \" & name of current track & \" by \" & artist of current track & \".\"\nelse\nreturn \"Nothing is playing.\"\nend if\nend tell")
    }

    public static func volume(_ v: InstantCommand.Volume) throws -> String {
        func now() throws -> Int { Int(try Shell.script("output volume of (get volume settings)")) ?? 0 }
        switch v {
        case .mute: _ = try Shell.script("set volume output muted true"); return "Muted."
        case .unmute: _ = try Shell.script("set volume output muted false"); return "Unmuted."
        case .set(let n): _ = try Shell.script("set volume output volume \(max(0, min(n, 100))) without output muted"); return "Volume is at \(max(0, min(n, 100)))%."
        case .up, .down: return try volume(.set(try now() + (v == .up ? 15 : -15)))
        }
    }
}
