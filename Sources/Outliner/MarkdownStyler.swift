import AppKit

/// Live Markdown styling for the editor.
///
/// Markup characters (`**`, `#`, `[`…`](url)`) are hidden, except on the line
/// that has the caret. Every formatted span carries a tooltip with its raw
/// Markdown, so hovering a formatted word shows the word with its formatting.
final class MarkdownStyler {
    var baseSize: CGFloat = 14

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
    private let link = rx(#"\[([^\]\n]+)\]\(([^)\s]+)(?:\s+"[^"]*")?\)"#)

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
        let tgt = target.map { ns.paragraphRange(for: $0) } ?? full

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
        ts.endEditing()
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
        for m in link.matches(in: s, range: lineRange) where free(m.range) {
            let text = m.range(at: 1)
            let close = NSMaxRange(m.range) - NSMaxRange(text)
            span(ts, ns, m.range, open: 1, close: close, revealed: revealed,
                 attributes: [.foregroundColor: NSColor.linkColor,
                              .underlineStyle: NSUnderlineStyle.single.rawValue])
        }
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
