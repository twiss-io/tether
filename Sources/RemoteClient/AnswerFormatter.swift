import Foundation

/// Splits an answer into prose (light Markdown) and code blocks, keeping code and file names intact.
public enum AnswerFormatter {
    public enum Block: Equatable, Sendable { case text(String), code(String) }

    public static func blocks(_ answer: String) -> [Block] {
        var out: [Block] = [], prose: [String] = [], code: [String] = []
        var inCode = false
        func flushProse() {
            let t = prose.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { out.append(.text(t)) }
            prose = []
        }
        for line in answer.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                if inCode { out.append(.code(code.joined(separator: "\n"))); code = [] } else { flushProse() }
                inCode.toggle()
                continue
            }
            if inCode { code.append(line) } else { prose.append(line) }
        }
        if inCode { out.append(.code(code.joined(separator: "\n"))) } else { flushProse() }
        return out
    }

    /// Markdown for prose, with underscores inside words and stray asterisks escaped, so `__init__.py`
    /// and `2 * 3` show as written while `**bold**` and `` `code` `` still work.
    public static func escapedMarkdown(_ text: String) -> String {
        var out = ""
        let chars = Array(text)
        var inCode = false
        for (i, c) in chars.enumerated() {
            let prev = i > 0 ? chars[i - 1] : " ", next = i + 1 < chars.count ? chars[i + 1] : " "
            if c == "`" { inCode.toggle(); out.append(c); continue }
            if inCode { out.append(c); continue }
            if c == "_" { out += "\\_"; continue }   // snake_case, __dunder__, file_names
            if c == "*" {
                let pairOpen = next == "*" || prev == "*"   // ** for bold stays
                if !pairOpen && (prev == " " || next == " ") { out += "\\*"; continue }
            }
            out.append(c)
        }
        return out
    }
}
