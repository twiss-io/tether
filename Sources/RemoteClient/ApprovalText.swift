import Foundation
import RemoteCore

/// How an approval's detail is shown: nothing may hide off-screen or behind invisible characters.
public enum ApprovalText {
    public static let collapsedLines = 4

    /// Roughly how many characters of the approval font fit on one line of a phone (kept low to be safe).
    public static let charsPerLine = 32

    /// Lines the detail takes once displayed: every kind of line break counts, and long lines wrap.
    public static func displayedLines(_ detail: String) -> Int {
        let breaks: Set<UInt32> = [0x0A, 0x0B, 0x0C, 0x0D, 0x85, 0x2028, 0x2029]
        var lines: [Int] = [0]
        for u in visible(detail).unicodeScalars {
            if breaks.contains(u.value) { lines.append(0) } else { lines[lines.count - 1] += 1 }
        }
        return lines.reduce(0) { $0 + max(1, ($1 + charsPerLine - 1) / charsPerLine) }
    }

    /// True when the detail won't fit the collapsed view.
    public static func needsExpansion(_ detail: String) -> Bool {
        displayedLines(detail) > collapsedLines
    }

    /// Control, zero-width and direction-changing characters shown as visible marks (tabs and newlines kept).
    public static func visible(_ s: String) -> String {
        var out = ""
        for u in s.unicodeScalars {
            switch u.value {
            case 0x0A, 0x09, 0x0B, 0x0C, 0x85, 0x2028, 0x2029: out.unicodeScalars.append(u)
            case 0x1B: out += "␛"
            case 0x0D: out += "␍"
            case 0x00..<0x20, 0x7F: out += "⟨\(String(format: "U+%04X", u.value))⟩"
            case 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x2069, 0xFEFF: out += "⟨\(String(format: "U+%04X", u.value))⟩"
            default: out.unicodeScalars.append(u)
            }
        }
        return out
    }
}

