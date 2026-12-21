import Foundation

/// Hashtags in document text: `#project`, `#work/client-a`. Tags are case-insensitive
/// and stored lower-cased. `#tag/sub` is a nested tag: filtering by `tag` includes it.
enum Tags {
    private static let tagBody = #"[\p{L}\p{N}_][\p{L}\p{N}_\-/]*"#
    /// A tag in running text (not part of a word, URL or heading marker).
    static let regex = try! NSRegularExpression(pattern: #"(?<![\p{L}\p{N}_#/&\]])#("# + tagBody + #")"#)
    private static let codeSpan = try! NSRegularExpression(pattern: #"`[^`\n]*`"#)
    private static let linkTarget = try! NSRegularExpression(pattern: #"\]\([^)\n]*\)|<[a-z]+://[^>\s]*>|[a-z]+://\S+"#,
                                                             options: .caseInsensitive)

    /// Ranges (in the given text) that may hold tags: everything but the title line,
    /// code blocks, code spans and link targets.
    static func matches(in text: String) -> [NSRange] {
        let ns = text as NSString
        var result: [NSRange] = []
        var inFence = false
        var lineNo = 0
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byLines, .substringNotRequired]) { _, line, _, _ in
            defer { lineNo += 1 }
            let s = ns.substring(with: line).trimmingCharacters(in: .whitespaces)
            if s.hasPrefix("```") || s.hasPrefix("~~~") { inFence.toggle(); return }
            if inFence || lineNo == 0 { return }
            let blocked = (codeSpan.matches(in: text, range: line) + linkTarget.matches(in: text, range: line)).map(\.range)
            for m in regex.matches(in: text, range: line) {
                guard !blocked.contains(where: { NSIntersectionRange($0, m.range).length > 0 }) else { continue }
                var r = m.range
                // A trailing "/" or "-" is punctuation, not part of the tag.
                while r.length > 1, let last = ns.substring(with: NSRange(location: NSMaxRange(r) - 1, length: 1)).first,
                      last == "/" || last == "-" { r.length -= 1 }
                let body = ns.substring(with: NSRange(location: r.location + 1, length: r.length - 1))
                if body.allSatisfy(\.isNumber) { continue } // "#1" is a number, not a tag
                result.append(r)
            }
        }
        return result
    }

    static func extract(from text: String) -> Set<String> {
        let ns = text as NSString
        return Set(matches(in: text).map { ns.substring(with: NSRange(location: $0.location + 1, length: $0.length - 1)).lowercased() })
    }

    static func normalize(_ raw: String) -> String? {
        var t = raw.trimmingCharacters(in: .whitespaces)
        while t.hasPrefix("#") { t.removeFirst() }
        t = t.replacingOccurrences(of: " ", with: "-").lowercased()
        let ok = !t.isEmpty && t.range(of: "^" + tagBody + "$", options: .regularExpression) != nil
        return ok && !t.allSatisfy(\.isNumber) ? t : nil
    }

    /// Does a document with these tags match the tag (nested tags included)?
    static func matches(_ tags: Set<String>, _ tag: String) -> Bool {
        tags.contains(tag) || tags.contains { $0.hasPrefix(tag + "/") }
    }

    /// Renames `old` (and `old/…`) to `new`, or deletes it when `new` is nil.
    static func replacing(_ old: String, with new: String?, in text: String) -> String {
        let ns = text as NSString
        var out = text
        for r in matches(in: text).reversed() {
            let body = ns.substring(with: NSRange(location: r.location + 1, length: r.length - 1))
            let lower = body.lowercased()
            guard lower == old || lower.hasPrefix(old + "/") else { continue }
            var range = r
            let replacement: String
            if let new {
                replacement = "#" + new + body.dropFirst(old.count)
            } else {
                replacement = ""
                // Also drop one space before the tag.
                if range.location > 0, ns.character(at: range.location - 1) == 32 {
                    range = NSRange(location: range.location - 1, length: range.length + 1)
                } else if NSMaxRange(range) < ns.length, ns.character(at: NSMaxRange(range)) == 32 {
                    range.length += 1
                }
            }
            out = (out as NSString).replacingCharacters(in: range, with: replacement)
        }
        if new == nil {
            // Remove lines that were only tags and are empty now (but not the blank line after the title).
            var lines = out.components(separatedBy: "\n")
            let before = text.components(separatedBy: "\n")
            if lines.count == before.count {
                for i in stride(from: lines.count - 1, through: 1, by: -1)
                where lines[i].trimmingCharacters(in: .whitespaces).isEmpty
                    && !before[i].trimmingCharacters(in: .whitespaces).isEmpty {
                    lines.remove(at: i)
                }
            }
            out = lines.joined(separator: "\n")
        }
        return out
    }

    /// Is the line nothing but tags (the tag line below the title)?
    static func isTagLine(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix("#"), !t.hasPrefix("# ") else { return false }
        let probe = "title\n" + t
        let found = matches(in: probe).reduce(0) { $0 + $1.length }
        return found == t.replacingOccurrences(of: " ", with: "").count
    }
}
