import Foundation

/// How Tether for Chrome reaches the Tether app.
public enum ChromeLink {
    public static let extensionId = "hmlkpjemlnjceeppgnobojfhfhpphcem"
    public static let origin = "chrome-extension://hmlkpjemlnjceeppgnobojfhfhpphcem/"
    public static let hostName = "io.tethermac.chrome"
    /// In the per-user temporary folder (mode 0700).
    public static var socketURL: URL {
        // Asked of macOS directly: programs Chrome starts may see a different TMPDIR.
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        let dir = confstr(_CS_DARWIN_USER_TEMP_DIR, &buf, buf.count) > 0 ? String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) : NSTemporaryDirectory()
        return URL(fileURLWithPath: dir).appendingPathComponent("tether-chrome.sock")
    }
}
