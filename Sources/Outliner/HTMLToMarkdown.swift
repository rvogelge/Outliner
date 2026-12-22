import Foundation

/// Converts the HTML that Apple Notes returns for a note body into Markdown.
/// Notes uses a small, regular subset: div/br, h1–h3, b/i/u/strike/tt, ul/ol/li,
/// a, table, img, blockquote.
enum HTMLToMarkdown {
    static func convert(_ html: String) -> String {
        var c = Converter()
        c.run(html)
        return c.result()
    }

    /// Converts a note body and removes its first line when that is the note's title.
    static func convertNote(_ html: String, title: String) -> String {
        var lines = convert(html).components(separatedBy: "\n")
        if let i = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            let plain = lines[i].trimmingCharacters(in: CharacterSet(charactersIn: "#*_~` ").union(.whitespaces))
            if plain == title.trimmingCharacters(in: .whitespaces) {
                lines.removeSubrange(0...i)
            }
        }
        while lines.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeFirst() }
        return lines.joined(separator: "\n")
    }

    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        let named = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}",
                     "ndash": "–", "mdash": "—", "hellip": "…", "laquo": "«", "raquo": "»",
                     "auml": "ä", "ouml": "ö", "uuml": "ü", "Auml": "Ä", "Ouml": "Ö", "Uuml": "Ü", "szlig": "ß"]
        var out = ""
        var rest = Substring(s)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            let after = rest[rest.index(after: amp)...]
            if let semi = after.prefix(10).firstIndex(of: ";") {
                let name = String(after[..<semi])
                var replacement: String?
                if name.hasPrefix("#x") || name.hasPrefix("#X") {
                    replacement = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String($0) }
                } else if name.hasPrefix("#") {
                    replacement = UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init).map { String($0) }
                } else {
                    replacement = named[name]
                }
                if let replacement {
                    out += replacement
                    rest = after[after.index(after: semi)...]
                    continue
                }
            }
            out += "&"
            rest = after
        }
        return out + rest
    }
}

private struct Converter {
    private var lines: [String] = []
    private var line = ""
    private var prefix = ""
    private var lineID = 0
    private var lists: [(ordered: Bool, n: Int)] = []
    private var inline: [(tag: String, marker: String, pos: Int, lineID: Int, href: String?)] = []
    private var quoteDepth = 0
    private var skipDepth = 0
    private var cellDepth = 0
    private var tableRow = 0
    private var rowCells = 0

    private static let token = try! NSRegularExpression(
        pattern: #"<!--[\s\S]*?-->|<(/?)([a-zA-Z][a-zA-Z0-9]*)([^>]*?)/?>|[^<]+|<"#)
    private static let href = try! NSRegularExpression(pattern: #"href\s*=\s*(?:"([^"]*)"|'([^']*)')"#, options: .caseInsensitive)
    private static let src = try! NSRegularExpression(pattern: #"\bsrc\s*=\s*(?:"([^"]*)"|'([^']*)')"#, options: .caseInsensitive)
    private static let dataName = try! NSRegularExpression(pattern: #"data-name\s*=\s*(?:"([^"]*)"|'([^']*)')"#, options: .caseInsensitive)

    private static func attribute(_ rx: NSRegularExpression, in attrs: String) -> String? {
        let ns = attrs as NSString
        guard let m = rx.firstMatch(in: attrs, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let r = m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range(at: 2)
        return HTMLToMarkdown.decodeEntities(ns.substring(with: r))
    }

    mutating func run(_ html: String) {
        let ns = html as NSString
        for m in Self.token.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            if m.range(at: 2).location != NSNotFound {
                let closing = m.range(at: 1).length > 0
                let tag = ns.substring(with: m.range(at: 2)).lowercased()
                let attrs = ns.substring(with: m.range(at: 3))
                closing ? close(tag) : open(tag, attrs)
            } else {
                let text = ns.substring(with: m.range)
                if text.hasPrefix("<!--") { continue }
                appendText(text)
            }
        }
    }

    mutating func result() -> String {
        flush()
        var out = lines.map { $0.replacingOccurrences(of: "\u{00A0}", with: " ") }
            .map { $0.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression) }
            .joined(separator: "\n")
        while out.contains("\n\n\n") { out = out.replacingOccurrences(of: "\n\n\n", with: "\n\n") }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Text

    private mutating func appendText(_ raw: String) {
        guard skipDepth == 0 else { return }
        var text = raw.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        if line.isEmpty { text = String(text.drop { $0 == " " }) }
        if line.hasSuffix(" ") && text.hasPrefix(" ") { text.removeFirst() }
        line += HTMLToMarkdown.decodeEntities(text)
    }

    private mutating func flush(force: Bool = false) {
        guard force || !line.trimmingCharacters(in: .whitespaces).isEmpty else {
            line = ""
            return
        }
        let quote = String(repeating: "> ", count: quoteDepth)
        lines.append(quote + prefix + line)
        line = ""
        prefix = ""
        lineID += 1
    }

    private var inCell: Bool { cellDepth > 0 }

    // MARK: Tags

    private mutating func open(_ tag: String, _ attrs: String) {
        if ["style", "script", "head", "title"].contains(tag) { skipDepth += 1; return }
        guard skipDepth == 0 else { return }
        switch tag {
        case "div", "p":
            if !inCell { flush() }
        case "br":
            if inCell { line += " " } else { flush(force: true) }
        case "h1", "h2", "h3", "h4", "h5", "h6":
            if !inCell {
                flush()
                prefix = String(repeating: "#", count: Int(String(tag.last!))!) + " "
            }
        case "ul", "ol":
            flush()
            lists.append((tag == "ol", 1))
        case "li":
            flush()
            let indent = String(repeating: "    ", count: max(0, lists.count - 1))
            if let last = lists.last, last.ordered {
                prefix = indent + "\(last.n). "
                lists[lists.count - 1].n += 1
            } else {
                prefix = indent + "- "
            }
        case "blockquote":
            flush()
            quoteDepth += 1
        case "b", "strong":
            pushInline(tag, "**")
        case "i", "em":
            pushInline(tag, "*")
        case "strike", "s", "del":
            pushInline(tag, "~~")
        case "tt", "code":
            pushInline(tag, "`")
        case "a":
            let ns = attrs as NSString
            var url: String?
            if let m = Self.href.firstMatch(in: attrs, range: NSRange(location: 0, length: ns.length)) {
                let r = m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range(at: 2)
                url = HTMLToMarkdown.decodeEntities(ns.substring(with: r))
            }
            inline.append((tag, "", line.count, lineID, url))
        case "img":
            // Images saved by the Notes importer arrive as file URLs; the importer
            // later moves them next to the document and rewrites the link.
            if let url = Self.attribute(Self.src, in: attrs), url.hasPrefix("file:") {
                let alt = (Self.attribute(Self.dataName, in: attrs) ?? "image")
                    .replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]", with: "")
                let image = "![\(alt)](\(url))"
                if inCell {
                    line += image
                } else {
                    flush()
                    lines.append(String(repeating: "> ", count: quoteDepth) + image)
                    lineID += 1
                }
            } else {
                line += "*[image]*"
            }
        case "hr":
            flush()
            lines.append("---")
        case "table":
            flush()
            tableRow = 0
        case "tr":
            flush()
            line = "| "
            rowCells = 0
        case "td", "th":
            cellDepth += 1
        default:
            break
        }
    }

    private mutating func close(_ tag: String) {
        if ["style", "script", "head", "title"].contains(tag) { skipDepth = max(0, skipDepth - 1); return }
        guard skipDepth == 0 else { return }
        switch tag {
        case "div", "p":
            if !inCell { flush() }
        case "h1", "h2", "h3", "h4", "h5", "h6", "li":
            if !inCell { flush() }
        case "ul", "ol":
            flush()
            if !lists.isEmpty { lists.removeLast() }
            if lists.isEmpty { lines.append("") }
        case "blockquote":
            flush()
            quoteDepth = max(0, quoteDepth - 1)
        case "b", "strong", "i", "em", "strike", "s", "del", "tt", "code", "a":
            popInline(tag)
        case "td", "th":
            cellDepth = max(0, cellDepth - 1)
            line = line.trimmingCharacters(in: .whitespaces) + " | "
            rowCells += 1
        case "tr":
            line = line.trimmingCharacters(in: .whitespaces)
            flush()
            if tableRow == 0, rowCells > 0 {
                lines.append("|" + String(repeating: " --- |", count: rowCells))
            }
            tableRow += 1
        case "table":
            flush()
            lines.append("")
        default:
            break
        }
    }

    private mutating func pushInline(_ tag: String, _ marker: String) {
        inline.append((tag, marker, line.count, lineID, nil))
    }

    private mutating func popInline(_ tag: String) {
        let equivalent: Set<String>
        switch tag {
        case "b", "strong": equivalent = ["b", "strong"]
        case "i", "em": equivalent = ["i", "em"]
        case "strike", "s", "del": equivalent = ["strike", "s", "del"]
        case "tt", "code": equivalent = ["tt", "code"]
        default: equivalent = [tag]
        }
        guard let idx = inline.lastIndex(where: { equivalent.contains($0.tag) }) else { return }
        let entry = inline.remove(at: idx)
        guard entry.lineID == lineID, entry.pos <= line.count else { return }

        let head = String(line.prefix(entry.pos))
        let content = String(line.dropFirst(entry.pos))
        let core = content.trimmingCharacters(in: .whitespaces)
        guard !core.isEmpty else { return }
        let lead = String(content.prefix { $0 == " " || $0 == "\u{00A0}" })
        let trail = String(content.reversed().prefix { $0 == " " || $0 == "\u{00A0}" })

        let wrapped: String
        if entry.tag == "a" {
            guard let url = entry.href, !url.isEmpty else { return }
            wrapped = core == url ? url : "[\(core)](\(url))"
        } else {
            wrapped = entry.marker + core + entry.marker
        }
        line = head + lead + wrapped + trail
    }
}
