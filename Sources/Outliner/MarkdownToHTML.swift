import Foundation

/// Small Markdown → HTML renderer for clipboard and mail (the subset the editor styles).
enum MarkdownToHTML {
    /// `imageBase`: folder that relative image links are resolved against.
    static func render(_ markdown: String, imageBase: URL?) -> String {
        var html: [String] = []
        var paragraph: [String] = []
        var lists: [(tag: String, indent: Int)] = []
        var quote: [String] = []
        var table: [[String]] = []
        var code: [String]? = nil

        func inline(_ s: String) -> String { renderInline(s, imageBase: imageBase) }
        func flushParagraph() {
            if !paragraph.isEmpty { html.append("<p>" + paragraph.map(inline).joined(separator: "<br>\n") + "</p>") }
            paragraph = []
        }
        func closeLists(to indent: Int = -1) {
            while let last = lists.last, last.indent > indent {
                html.append("</\(last.tag)>")
                lists.removeLast()
            }
        }
        func flushQuote() {
            if !quote.isEmpty { html.append("<blockquote>" + quote.map(inline).joined(separator: "<br>\n") + "</blockquote>") }
            quote = []
        }
        func flushTable() {
            guard !table.isEmpty else { return }
            var rows = table
            let head = rows.removeFirst()
            var out = "<table><thead><tr>" + head.map { "<th>\(inline($0))</th>" }.joined() + "</tr></thead><tbody>"
            for r in rows where !r.allSatisfy({ $0.allSatisfy { "-: ".contains($0) } }) {
                out += "<tr>" + r.map { "<td>\(inline($0))</td>" }.joined() + "</tr>"
            }
            html.append(out + "</tbody></table>")
            table = []
        }
        func flushAll() { flushParagraph(); closeLists(); flushQuote(); flushTable() }

        let listRx = try! NSRegularExpression(pattern: #"^(\s*)([-*+]|\d+[.)])\s+(\[[ xX]\]\s+)?(.*)$"#)
        let headingRx = try! NSRegularExpression(pattern: #"^(#{1,6})\s+(.*)$"#)

        for line in markdown.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if var c = code {
                if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                    html.append("<pre><code>" + escape(c.joined(separator: "\n")) + "</code></pre>")
                    code = nil
                } else {
                    c.append(line)
                    code = c
                }
                continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { flushAll(); code = []; continue }
            if trimmed.isEmpty { flushAll(); continue }

            let ns = line as NSString
            let full = NSRange(location: 0, length: ns.length)
            if let m = headingRx.firstMatch(in: line, range: full) {
                flushAll()
                let level = m.range(at: 1).length
                html.append("<h\(level)>\(inline(ns.substring(with: m.range(at: 2))))</h\(level)>")
                continue
            }
            if trimmed.range(of: #"^([-*_])(\s*\1){2,}$"#, options: .regularExpression) != nil {
                flushAll(); html.append("<hr>"); continue
            }
            if trimmed.hasPrefix(">") {
                flushParagraph(); closeLists(); flushTable()
                quote.append(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces))
                continue
            }
            if trimmed.hasPrefix("|") {
                flushParagraph(); closeLists(); flushQuote()
                var cells = trimmed.split(separator: "|", omittingEmptySubsequences: false).map {
                    $0.trimmingCharacters(in: .whitespaces)
                }
                if cells.first == "" { cells.removeFirst() }
                if cells.last == "" { cells.removeLast() }
                table.append(cells)
                continue
            }
            if let m = listRx.firstMatch(in: line, range: full) {
                flushParagraph(); flushQuote(); flushTable()
                let indent = m.range(at: 1).length
                let marker = ns.substring(with: m.range(at: 2))
                let tag = marker.first!.isNumber ? "ol" : "ul"
                closeLists(to: indent)
                if lists.last == nil || lists.last!.indent < indent || lists.last!.tag != tag {
                    if let last = lists.last, last.indent == indent { html.append("</\(last.tag)>"); lists.removeLast() }
                    html.append("<\(tag)>")
                    lists.append((tag, indent))
                }
                var text = inline(ns.substring(with: m.range(at: 4)))
                if m.range(at: 3).location != NSNotFound {
                    text = (ns.substring(with: m.range(at: 3)).lowercased().contains("x") ? "☑︎ " : "☐ ") + text
                }
                html.append("<li>\(text)</li>")
                continue
            }
            closeLists(); flushQuote(); flushTable()
            paragraph.append(line)
        }
        if let c = code { html.append("<pre><code>" + escape(c.joined(separator: "\n")) + "</code></pre>") }
        flushAll()
        return html.joined(separator: "\n")
    }

    static func page(body: String, title: String) -> String {
        """
        <!DOCTYPE html><html><head><meta charset="utf-8"><title>\(escape(title))</title>
        <style>
        body { font: 14px -apple-system, Helvetica, sans-serif; line-height: 1.45; }
        code, pre { font-family: Menlo, monospace; font-size: 12px; background: #f2f2f2; }
        pre { padding: 8px; } blockquote { color: #555; border-left: 3px solid #ccc; margin-left: 0; padding-left: 10px; }
        table { border-collapse: collapse; } td, th { border: 1px solid #ccc; padding: 4px 8px; }
        img { max-width: 600px; }
        </style></head><body>
        \(body)
        </body></html>
        """
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static let rules: [(NSRegularExpression, (NSTextCheckingResult, NSString, URL?) -> String)] = {
        func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p) }
        return [
            (rx(#"!\[([^\]\n]*)\]\(([^)\s]+)\)"#), { m, ns, base in
                let alt = ns.substring(with: m.range(at: 1)), link = ns.substring(with: m.range(at: 2))
                var src = link
                if let name = ImageRefs.localName(link), let base { src = base.appendingPathComponent(name).absoluteString }
                return "<img src=\"\(escape(src))\" alt=\"\(escape(alt))\">"
            }),
            (rx(#"\[([^\]\n]+)\]\(([^)\s]+)\)"#), { m, ns, _ in
                "<a href=\"\(escape(ns.substring(with: m.range(at: 2))))\">\(escape(ns.substring(with: m.range(at: 1))))</a>"
            }),
        ]
    }()

    private static let emphasis: [(NSRegularExpression, String)] = [
        (try! NSRegularExpression(pattern: #"\*\*\*(?=\S)(.+?)(?<=\S)\*\*\*"#), "<b><i>$1</i></b>"),
        (try! NSRegularExpression(pattern: #"\*\*(?=\S)(.+?)(?<=\S)\*\*"#), "<b>$1</b>"),
        (try! NSRegularExpression(pattern: #"(?<![\w_])__(?=\S)(.+?)(?<=\S)__(?![\w_])"#), "<b>$1</b>"),
        (try! NSRegularExpression(pattern: #"(?<![*\\])\*(?![\s*])(.+?)(?<![\s*\\])\*(?!\*)"#), "<i>$1</i>"),
        (try! NSRegularExpression(pattern: #"(?<![\w_])_(?![\s_])(.+?)(?<![\s_])_(?![\w_])"#), "<i>$1</i>"),
        (try! NSRegularExpression(pattern: #"~~(?=\S)(.+?)(?<=\S)~~"#), "<s>$1</s>"),
    ]

    /// Inline Markdown → HTML. Code spans, images and links are swapped for
    /// placeholders first so emphasis rules cannot break them.
    static func renderInline(_ text: String, imageBase: URL?) -> String {
        var placeholders: [String] = []
        func hold(_ html: String) -> String {
            placeholders.append(html)
            return "\u{E000}\(placeholders.count - 1)\u{E001}"
        }
        var s = text
        let codeRx = try! NSRegularExpression(pattern: #"`([^`\n]+)`"#)
        s = replace(codeRx, in: s) { m, ns in hold("<code>" + escape(ns.substring(with: m.range(at: 1))) + "</code>") }
        for (rx, make) in rules {
            s = replace(rx, in: s) { m, ns in hold(make(m, ns, imageBase)) }
        }
        s = escape(s)
        for (rx, template) in emphasis {
            s = rx.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: template)
        }
        for (i, h) in placeholders.enumerated().reversed() {
            s = s.replacingOccurrences(of: "\u{E000}\(i)\u{E001}", with: h)
        }
        return s
    }

    private static func replace(_ rx: NSRegularExpression, in s: String,
                                _ make: (NSTextCheckingResult, NSString) -> String) -> String {
        let ns = s as NSString
        var out = ""
        var last = 0
        for m in rx.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            out += make(m, ns)
            last = NSMaxRange(m.range)
        }
        return out + ns.substring(from: last)
    }
}
