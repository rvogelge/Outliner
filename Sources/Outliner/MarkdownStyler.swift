import AppKit

/// Live Markdown styling for the editor.
///
/// Markup characters (`**`, `#`, `[`…`](url)`) are hidden, except on the line
/// that has the caret. Every formatted span carries a tooltip with its raw
/// Markdown, so hovering a formatted word shows the word with its formatting.
final class MarkdownStyler {
    var baseSize: CGFloat = 14
    /// Folder of the current document, for resolving image links.
    var documentFolder: URL?
    var maxImageWidth: CGFloat = 480

    private static let hiddenFont = NSFont.systemFont(ofSize: 0.01)

    private static func rx(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: [])
    }

    private let titlePrefix = rx(#"^#*\s*"#)
    private let heading = rx(#"^(#{1,6})\s+"#)
    private let quote = rx(#"^\s*>\s?"#)
    private let list = rx(#"^(\s*)([-*+]|\d+[.)])\s+(\[[ xX]\]\s+)?"#)
    private let rule = rx(#"^\s*([-*_])(\s*\1){2,}\s*$"#)

    private let code = rx(#"`([^`\n]+)`"#)
    private let boldItalic = rx(#"(?<![*\\])\*\*\*(?=\S)(.+?)(?<=\S)\*\*\*(?!\*)"#)
    private let boldStar = rx(#"(?<![*\\])\*\*(?=\S)(.+?)(?<=\S)\*\*(?!\*)"#)
    private let boldUnder = rx(#"(?<![\w_\\])__(?=\S)(.+?)(?<=\S)__(?![\w_])"#)
    private let italicStar = rx(#"(?<![*\\])\*(?![\s*])(.+?)(?<![\s*\\])\*(?!\*)"#)
    private let italicUnder = rx(#"(?<![\w_\\])_(?![\s_])(.+?)(?<![\s_\\])_(?![\w_])"#)
    private let strike = rx(#"~~(?=\S)(.+?)(?<=\S)~~"#)
    private let link = rx(#"(?<!!)\[([^\]\n]+)\]\(([^)\s]+)(?:\s+"[^"]*")?\)"#)
    private let bareURL = rx(#"\b(?:https?://|www\.)[^\s<>()\[\]]+[^\s<>()\[\].,;:!?'"]"#)

    // MARK: Fonts & colors

    var bodyFont: NSFont { .systemFont(ofSize: baseSize) }
    private var titleFont: NSFont { .systemFont(ofSize: baseSize * 2, weight: .bold) }
    private func headingFont(_ level: Int) -> NSFont {
        let scale: [CGFloat] = [1, 1.6, 1.38, 1.2, 1.08, 1, 1]
        return .systemFont(ofSize: baseSize * scale[min(level, 6)], weight: level <= 2 ? .bold : .semibold)
    }
    private func monoFont(_ size: CGFloat) -> NSFont { .monospacedSystemFont(ofSize: size * 0.9, weight: .regular) }

    private static let codeBackground = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.08) : NSColor(white: 0, alpha: 0.05)
    }

    private var bodyParagraph: NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 3
        p.paragraphSpacing = 4
        return p
    }

    var baseAttributes: [NSAttributedString.Key: Any] {
        [.font: bodyFont, .foregroundColor: NSColor.textColor, .paragraphStyle: bodyParagraph]
    }

    // MARK: Styling

    /// Styles `target` (whole paragraphs) or the full text. `reveal` is the
    /// paragraph range with the caret, where markup stays visible.
    func style(_ ts: NSTextStorage, reveal: NSRange, target: NSRange? = nil) {
        let ns = ts.string as NSString
        let full = NSRange(location: 0, length: ns.length)
        var tgt = target.map { ns.paragraphRange(for: $0) } ?? full
        // A table is laid out as a whole: restyle all of it when any row is touched.
        let tables = tableBlocks(ns)
        for t in tables where NSIntersectionRange(t.full, tgt).length > 0 || NSLocationInRange(tgt.location, t.full) {
            tgt = NSUnionRange(tgt, t.full)
        }

        ts.beginEditing()
        ts.setAttributes(baseAttributes, range: tgt)

        var inFence = false
        var lineNo = 0
        ns.enumerateSubstrings(in: full, options: [.byLines, .substringNotRequired]) { _, lineRange, enclosing, stop in
            defer { lineNo += 1 }
            let line = ns.substring(with: lineRange)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let isFence = trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~")
            let isCode = inFence || isFence
            if isFence { inFence.toggle() }

            if enclosing.location > NSMaxRange(tgt) { stop.pointee = true; return }
            guard NSIntersectionRange(enclosing, tgt).length > 0 || enclosing.location == tgt.location else { return }

            let revealed = Self.isRevealed(lineRange, reveal)
            if isCode {
                self.styleCodeLine(ts, lineRange: lineRange, enclosing: enclosing, isFence: isFence)
            } else if lineNo == 0 {
                self.styleTitle(ts, ns, lineRange: lineRange, revealed: revealed)
                self.styleInline(ts, ns, lineRange: lineRange, revealed: revealed)
            } else {
                self.styleBlock(ts, ns, line: line, lineRange: lineRange, revealed: revealed)
                self.styleInline(ts, ns, lineRange: lineRange, revealed: revealed)
            }
        }
        for t in tables where NSIntersectionRange(t.full, tgt).length > 0 {
            styleTable(ts, ns, t, reveal: reveal)
        }
        ts.endEditing()
    }

    // MARK: Tables

    struct TableBlock {
        let rows: [NSRange]   // line ranges without newline; rows[1] is the |---| row
        let full: NSRange     // all lines including newlines
    }

    private let tableSeparator = rx(#"^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)+\|?\s*$|^\s*\|\s*:?-+:?\s*\|\s*$"#)

    /// GitHub-style tables: a row with pipes, a |---| row, then rows with pipes (not in code blocks).
    func tableBlocks(_ ns: NSString) -> [TableBlock] {
        var lines: [(range: NSRange, enclosing: NSRange, code: Bool)] = []
        var inFence = false
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byLines, .substringNotRequired]) { _, r, e, _ in
            let t = ns.substring(with: r).trimmingCharacters(in: .whitespaces)
            let fence = t.hasPrefix("```") || t.hasPrefix("~~~")
            lines.append((r, e, inFence || fence))
            if fence { inFence.toggle() }
        }
        var blocks: [TableBlock] = []
        var i = 1   // never the title line
        while i + 1 < lines.count {
            let head = lines[i], sep = lines[i + 1]
            guard !head.code, !sep.code, ns.substring(with: head.range).contains("|"),
                  tableSeparator.firstMatch(in: ns as String, range: sep.range) != nil else { i += 1; continue }
            var j = i + 2
            while j < lines.count, !lines[j].code, ns.substring(with: lines[j].range).contains("|") { j += 1 }
            let rows = lines[i..<j].map(\.range)
            blocks.append(TableBlock(rows: rows, full: NSUnionRange(lines[i].enclosing, lines[j - 1].enclosing)))
            i = j
        }
        return blocks
    }

    private enum Alignment { case left, center, right }

    /// Pipe positions of a row, ignoring escaped pipes and pipes inside `code`.
    private func cells(of row: NSRange, in ns: NSString) -> (cells: [NSRange], opening: [Int?]) {
        var pipes: [Int] = []
        var inCode = false
        for i in row.location..<NSMaxRange(row) {
            let c = ns.character(at: i)
            if c == 96 { inCode.toggle() }                     // `
            if c == 124, !inCode, i == row.location || ns.character(at: i - 1) != 92 { pipes.append(i) }  // | not after \
        }
        let text = ns.substring(with: row)
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        var bounds = pipes
        if !trimmed.hasPrefix("|") { bounds.insert(row.location - 1, at: 0) }
        if !trimmed.hasSuffix("|") { bounds.append(NSMaxRange(row)) }
        var cells: [NSRange] = [], opening: [Int?] = []
        for (a, b) in zip(bounds, bounds.dropFirst()) {
            cells.append(NSRange(location: a + 1, length: max(0, b - a - 1)))
            opening.append(a >= row.location ? a : nil)
        }
        return (cells, opening)
    }

    private static let tableHeaderBackground = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.10) : NSColor(white: 0, alpha: 0.06)
    }
    private static let tableStripe = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.04) : NSColor(white: 0, alpha: 0.025)
    }

    private func styleTable(_ ts: NSTextStorage, _ ns: NSString, _ table: TableBlock, reveal: NSRange) {
        let revealed = NSIntersectionRange(table.full, reveal).length > 0 || NSLocationInRange(reveal.location, table.full)
        let parsed = table.rows.map { cells(of: $0, in: ns) }

        // Column alignment from the |:---:| row.
        let alignments: [Alignment] = parsed[1].cells.map { cell in
            let t = ns.substring(with: cell).trimmingCharacters(in: .whitespaces)
            if t.hasPrefix(":") && t.hasSuffix(":") { return .center }
            return t.hasSuffix(":") ? .right : .left
        }

        // Rows sit flush against each other; the hidden |---| row takes no height.
        let rowStyle = NSMutableParagraphStyle()
        rowStyle.lineSpacing = 2
        rowStyle.paragraphSpacing = 0
        rowStyle.paragraphSpacingBefore = 0
        let collapsed = NSMutableParagraphStyle()
        collapsed.maximumLineHeight = 1
        collapsed.minimumLineHeight = 1
        collapsed.paragraphSpacing = 0
        for (r, row) in table.rows.enumerated() {
            let p = parsed[r]
            let paragraph = ns.paragraphRange(for: row)
            ts.addAttribute(.paragraphStyle, value: (r == 1 && !revealed) ? collapsed : rowStyle, range: paragraph)
            for pipe in p.opening.compactMap({ $0 }) + p.cells.compactMap({ NSMaxRange($0) < NSMaxRange(row) && ns.character(at: NSMaxRange($0)) == 124 ? NSMaxRange($0) : nil }) {
                ts.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: NSRange(location: pipe, length: 1))
            }
            if r == 0 {
                for cell in p.cells where cell.length > 0 {
                    transformFont(ts, cell) { NSFontManager.shared.convert($0, toHaveTrait: .boldFontMask) }
                }
                ts.addAttribute(.backgroundColor, value: Self.tableHeaderBackground, range: row)
            } else if r == 1 {
                if revealed {
                    ts.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: row)
                } else {
                    ts.addAttributes([.font: Self.hiddenFont, .foregroundColor: NSColor.clear], range: row)
                }
            } else if r % 2 == 1 {
                ts.addAttribute(.backgroundColor, value: Self.tableStripe, range: row)
            }
        }

        // Column widths from the rendered cells; pad each cell with kerning (the text is unchanged).
        let columns = parsed.map(\.cells.count).max() ?? 0
        var widths = [CGFloat](repeating: 0, count: columns)
        for (r, p) in parsed.enumerated() where r != 1 {
            for (c, cell) in p.cells.enumerated() {
                widths[c] = max(widths[c], cell.length > 0 ? ts.attributedSubstring(from: cell).size().width : 0)
            }
        }
        for (r, p) in parsed.enumerated() where r != 1 {
            for (c, cell) in p.cells.enumerated() {
                let width = cell.length > 0 ? ts.attributedSubstring(from: cell).size().width : 0
                let extra = widths[c] - width + 6
                guard extra > 0.5 else { continue }
                let alignment = c < alignments.count ? alignments[c] : .left
                let before = p.opening[c]                       // the pipe left of the cell
                let after = cell.length > 0 ? NSMaxRange(cell) - 1 : before  // last character of the cell
                func pad(_ index: Int?, _ amount: CGFloat) {
                    guard let index, amount > 0 else { return }
                    let current = ts.attribute(.kern, at: index, effectiveRange: nil) as? CGFloat ?? 0
                    ts.addAttribute(.kern, value: current + amount, range: NSRange(location: index, length: 1))
                }
                switch alignment {
                case .left: pad(after ?? before, extra)
                case .right: before != nil ? pad(before, extra) : pad(after, extra)
                case .center:
                    if before != nil { pad(before, extra / 2); pad(after, extra / 2) } else { pad(after, extra) }
                }
            }
        }
    }

    private static func isRevealed(_ line: NSRange, _ reveal: NSRange) -> Bool {
        if reveal.location == NSNotFound { return false }
        if reveal.length == 0 {
            return reveal.location >= line.location && reveal.location <= NSMaxRange(line)
        }
        return NSIntersectionRange(line, reveal).length > 0
            || (reveal.location >= line.location && reveal.location <= NSMaxRange(line))
    }

    private func styleTitle(_ ts: NSTextStorage, _ ns: NSString, lineRange: NSRange, revealed: Bool) {
        let p = NSMutableParagraphStyle()
        p.paragraphSpacing = baseSize * 0.9
        ts.addAttributes([.font: titleFont, .paragraphStyle: p], range: lineRange)
        if let m = titlePrefix.firstMatch(in: ns as String, range: lineRange), m.range.length > 0 {
            marker(ts, m.range, revealed: revealed)
        }
    }

    private func styleBlock(_ ts: NSTextStorage, _ ns: NSString, line: String, lineRange: NSRange, revealed: Bool) {
        let s = ns as String
        if let m = heading.firstMatch(in: s, range: lineRange) {
            let level = m.range(at: 1).length
            ts.addAttribute(.font, value: headingFont(level), range: lineRange)
            let p = NSMutableParagraphStyle()
            p.paragraphSpacingBefore = baseSize * 0.6
            p.paragraphSpacing = baseSize * 0.3
            ts.addAttribute(.paragraphStyle, value: p, range: lineRange)
            let content = NSRange(location: NSMaxRange(m.range), length: NSMaxRange(lineRange) - NSMaxRange(m.range))
            if content.length > 0 { ts.addAttribute(.toolTip, value: line, range: content) }
            marker(ts, m.range, revealed: revealed)
            return
        }
        if rule.firstMatch(in: s, range: lineRange) != nil {
            ts.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: lineRange)
            return
        }
        if let m = quote.firstMatch(in: s, range: lineRange) {
            ts.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: lineRange)
            transformFont(ts, lineRange) { NSFontManager.shared.convert($0, toHaveTrait: .italicFontMask) }
            ts.addAttribute(.foregroundColor, value: NSColor.controlAccentColor, range: m.range)
            return
        }
        if let m = list.firstMatch(in: s, range: lineRange) {
            let markerRange = m.range(at: 2)
            ts.addAttributes([.foregroundColor: NSColor.controlAccentColor,
                              .font: NSFont.systemFont(ofSize: baseSize, weight: .semibold)], range: markerRange)
            let task = m.range(at: 3)
            if task.location != NSNotFound {
                let done = ns.substring(with: task).lowercased().contains("x")
                ts.addAttribute(.foregroundColor, value: NSColor.controlAccentColor, range: task)
                if done {
                    let rest = NSRange(location: NSMaxRange(task), length: NSMaxRange(lineRange) - NSMaxRange(task))
                    ts.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue,
                                      .foregroundColor: NSColor.secondaryLabelColor], range: rest)
                }
            }
            // Hanging indent so wrapped lines line up with the text, not the bullet.
            let prefix = ns.substring(with: m.range) as NSString
            let indent = prefix.size(withAttributes: [.font: bodyFont]).width
            let p = bodyParagraph.mutableCopy() as! NSMutableParagraphStyle
            p.headIndent = indent
            ts.addAttribute(.paragraphStyle, value: p, range: lineRange)
        }
    }

    private func styleCodeLine(_ ts: NSTextStorage, lineRange: NSRange, enclosing: NSRange, isFence: Bool) {
        ts.addAttributes([.font: monoFont(baseSize), .backgroundColor: Self.codeBackground], range: enclosing)
        if isFence {
            ts.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: lineRange)
        }
    }

    private func styleInline(_ ts: NSTextStorage, _ ns: NSString, lineRange: NSRange, revealed: Bool) {
        guard lineRange.length > 1 else { return }
        let s = ns as String
        var codeRanges: [NSRange] = []

        for m in code.matches(in: s, range: lineRange) {
            codeRanges.append(m.range)
            let content = m.range(at: 1)
            let size = (ts.attribute(.font, at: content.location, effectiveRange: nil) as? NSFont)?.pointSize ?? baseSize
            ts.addAttributes([.font: monoFont(size), .backgroundColor: Self.codeBackground,
                              .toolTip: ns.substring(with: m.range)], range: content)
            markers(ts, m.range, open: 1, close: 1, revealed: revealed)
        }

        func free(_ r: NSRange, _ extra: [NSRange] = []) -> Bool {
            !(codeRanges + extra).contains { NSIntersectionRange($0, r).length > 0 }
        }

        var tripleRanges: [NSRange] = []
        for m in boldItalic.matches(in: s, range: lineRange) where free(m.range) {
            tripleRanges.append(m.range)
            span(ts, ns, m.range, open: 3, close: 3, revealed: revealed) {
                NSFontManager.shared.convert(NSFontManager.shared.convert($0, toHaveTrait: .boldFontMask),
                                             toHaveTrait: .italicFontMask)
            }
        }
        for rx in [boldStar, boldUnder] {
            for m in rx.matches(in: s, range: lineRange) where free(m.range, tripleRanges) {
                span(ts, ns, m.range, open: 2, close: 2, revealed: revealed) {
                    NSFontManager.shared.convert($0, toHaveTrait: .boldFontMask)
                }
            }
        }
        for rx in [italicStar, italicUnder] {
            for m in rx.matches(in: s, range: lineRange) where free(m.range, tripleRanges) {
                span(ts, ns, m.range, open: 1, close: 1, revealed: revealed) {
                    NSFontManager.shared.convert($0, toHaveTrait: .italicFontMask)
                }
            }
        }
        for m in strike.matches(in: s, range: lineRange) where free(m.range) {
            span(ts, ns, m.range, open: 2, close: 2, revealed: revealed,
                 attributes: [.strikethroughStyle: NSUnderlineStyle.single.rawValue])
        }
        styleImages(ts, ns, lineRange: lineRange, revealed: revealed, excluded: codeRanges)
        if lineRange.location > 0 { styleTags(ts, ns, lineRange: lineRange) }
        var linkRanges: [NSRange] = []
        for m in link.matches(in: s, range: lineRange) where free(m.range) {
            let text = m.range(at: 1)
            let close = NSMaxRange(m.range) - NSMaxRange(text)
            span(ts, ns, m.range, open: 1, close: close, revealed: revealed,
                 attributes: [.foregroundColor: NSColor.linkColor,
                              .underlineStyle: NSUnderlineStyle.single.rawValue])
            if let url = resolveLink(ns.substring(with: m.range(at: 2))) {
                ts.addAttribute(.outlinerLink, value: url, range: m.range)
            }
            linkRanges.append(m.range)
        }
        for m in bareURL.matches(in: s, range: lineRange) where free(m.range, linkRanges) {
            var attrs: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.linkColor,
                                                        .underlineStyle: NSUnderlineStyle.single.rawValue]
            if let url = resolveLink(ns.substring(with: m.range)) { attrs[.outlinerLink] = url }
            ts.addAttributes(attrs, range: m.range)
        }
    }

    /// The URL a Markdown link target points to: web and mail addresses as
    /// they are, `www.…` as https, other paths relative to the document folder.
    func resolveLink(_ raw: String) -> URL? {
        var target = raw.trimmingCharacters(in: .whitespaces)
        if target.hasPrefix("<"), target.hasSuffix(">") { target = String(target.dropFirst().dropLast()) }
        guard !target.isEmpty, !target.hasPrefix("#") else { return nil }
        if target.lowercased().hasPrefix("www.") { return URL(string: "https://" + target) }
        if let url = URL(string: target), let scheme = url.scheme, scheme.count > 1 { return url }
        let path = (target.removingPercentEncoding ?? target).components(separatedBy: "#")[0]
        if path.hasPrefix("/") { return URL(fileURLWithPath: path) }
        if path.hasPrefix("~") { return URL(fileURLWithPath: (path as NSString).expandingTildeInPath) }
        return documentFolder?.appendingPathComponent(path).standardizedFileURL
    }

    // MARK: Tags

    private static let tagBackground = NSColor(name: nil) { appearance in
        NSColor.controlAccentColor.withAlphaComponent(appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? 0.25 : 0.12)
    }

    private func styleTags(_ ts: NSTextStorage, _ ns: NSString, lineRange: NSRange) {
        // Tags are found per document; check this line (as a non-title line).
        let line = ns.substring(with: lineRange)
        for r in Tags.matches(in: "x\n" + line) {
            let range = NSRange(location: lineRange.location + r.location - 2, length: r.length)
            ts.addAttributes([.foregroundColor: NSColor.controlAccentColor, .backgroundColor: Self.tagBackground], range: range)
        }
    }

    // MARK: Images

    private func styleImages(_ ts: NSTextStorage, _ ns: NSString, lineRange: NSRange, revealed: Bool, excluded: [NSRange]) {
        var extraHeight: CGFloat = 0
        for m in ImageRefs.regex.matches(in: ns as String, range: lineRange)
        where !excluded.contains(where: { NSIntersectionRange($0, m.range).length > 0 }) {
            let raw = ns.substring(with: m.range)
            let link = ns.substring(with: m.range(at: 2))
            guard let name = ImageRefs.localName(link), let folder = documentFolder,
                  let image = ImageCache.shared.image(at: folder.appendingPathComponent(name)),
                  image.size.width > 0, image.size.height > 0 else {
                ts.addAttributes([.foregroundColor: NSColor.secondaryLabelColor,
                                  .toolTip: raw + "  (image not found)"], range: m.range)
                continue
            }
            let width = min(image.size.width, maxImageWidth)
            let size = NSSize(width: width, height: image.size.height * width / image.size.width)
            extraHeight += size.height + 8
            ts.addAttributes([.outlinerImage: InlineImage(image: image, size: size), .toolTip: raw], range: m.range)
            if revealed {
                ts.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: m.range)
            } else {
                ts.addAttributes([.font: Self.hiddenFont, .foregroundColor: NSColor.clear], range: m.range)
            }
        }
        guard extraHeight > 0 else { return }
        let current = ts.attribute(.paragraphStyle, at: lineRange.location, effectiveRange: nil) as? NSParagraphStyle ?? bodyParagraph
        let p = current.mutableCopy() as! NSMutableParagraphStyle
        p.paragraphSpacing += extraHeight + 4
        ts.addAttribute(.paragraphStyle, value: p, range: lineRange)
    }

    // MARK: Helpers

    private func span(_ ts: NSTextStorage, _ ns: NSString, _ r: NSRange, open: Int, close: Int, revealed: Bool,
                      attributes: [NSAttributedString.Key: Any] = [:], font: ((NSFont) -> NSFont)? = nil) {
        let content = NSRange(location: r.location + open, length: r.length - open - close)
        guard content.length > 0 else { return }
        if let font { transformFont(ts, content, font) }
        if !attributes.isEmpty { ts.addAttributes(attributes, range: content) }
        ts.addAttribute(.toolTip, value: ns.substring(with: r), range: content)
        markers(ts, r, open: open, close: close, revealed: revealed)
    }

    private func markers(_ ts: NSTextStorage, _ r: NSRange, open: Int, close: Int, revealed: Bool) {
        marker(ts, NSRange(location: r.location, length: open), revealed: revealed)
        marker(ts, NSRange(location: NSMaxRange(r) - close, length: close), revealed: revealed)
    }

    private func marker(_ ts: NSTextStorage, _ r: NSRange, revealed: Bool) {
        if revealed {
            ts.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: r)
        } else {
            ts.addAttributes([.font: Self.hiddenFont, .foregroundColor: NSColor.clear], range: r)
        }
    }

    private func transformFont(_ ts: NSTextStorage, _ range: NSRange, _ f: (NSFont) -> NSFont) {
        ts.enumerateAttribute(.font, in: range) { value, r, _ in
            let font = value as? NSFont ?? bodyFont
            ts.addAttribute(.font, value: f(font), range: r)
        }
    }
}
