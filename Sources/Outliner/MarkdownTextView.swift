import AppKit

/// Plain-text Markdown editor with formatting commands for the Format menu.
final class MarkdownTextView: NSTextView {
    var onEscape: (() -> Void)?
    /// Images to add at a character index (drop, paste or Insert Image…).
    var onInsertImages: (([ImageSource], Int) -> Void)?
    var onChooseImages: (() -> Void)?
    /// Rename the image file (decoded name) referenced in the document.
    var onRenameImage: ((String) -> Void)?

    // MARK: - Images: drawing

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let lm = layoutManager, let tc = textContainer, let ts = textStorage, ts.length > 0 else { return }
        // Look a bit above the dirty rect: an image is drawn below its own line.
        var area = dirtyRect
        area.origin.y -= 2000
        area.size.height += 2000
        let glyphs = lm.glyphRange(forBoundingRect: area, in: tc)
        let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let ns = string as NSString
        var offsets: [Int: CGFloat] = [:]
        ts.enumerateAttribute(.outlinerImage, in: chars) { value, range, _ in
            guard let info = value as? InlineImage else { return }
            let para = ns.paragraphRange(for: range)
            var last = NSMaxRange(para) - 1
            if last > para.location, ns.character(at: last) == 10 { last -= 1 }
            let glyph = lm.glyphIndexForCharacter(at: max(para.location, last))
            let used = lm.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            let offset = offsets[para.location, default: 0]
            let origin = textContainerOrigin
            let rect = NSRect(x: origin.x + tc.lineFragmentPadding,
                              y: origin.y + used.maxY + 6 + offset,
                              width: info.size.width, height: info.size.height)
            offsets[para.location] = offset + info.size.height + 8
            guard rect.intersects(dirtyRect) else { return }
            info.image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1,
                            respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
        }
    }

    // MARK: - Images: drop, paste, insert

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        super.acceptableDragTypes + [.fileURL, .png, .tiff]
            + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let op = super.draggingEntered(sender)
        return hasImages(sender) ? .copy : op
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let op = super.draggingUpdated(sender)
        return hasImages(sender) ? .copy : op
    }

    private func hasImages(_ sender: NSDraggingInfo) -> Bool {
        isEditable && !ImageRefs.sources(from: sender.draggingPasteboard, preferText: false).isEmpty
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let sources = ImageRefs.sources(from: sender.draggingPasteboard, preferText: false)
        guard isEditable, !sources.isEmpty, let onInsertImages else { return super.performDragOperation(sender) }
        let index = characterIndexForInsertion(at: convert(sender.draggingLocation, from: nil))
        cleanUpAfterDragOperation()
        window?.makeFirstResponder(self)
        onInsertImages(sources, index)
        return true
    }

    override func paste(_ sender: Any?) {
        let sources = ImageRefs.sources(from: .general, preferText: true)
        if isEditable, !sources.isEmpty, let onInsertImages {
            onInsertImages(sources, selectedRange().location)
        } else {
            super.paste(sender)
        }
    }

    @objc func insertImage(_ sender: Any?) { onChooseImages?() }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        let index = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        let ns = string as NSString
        guard index <= ns.length else { return menu }
        let para = ns.paragraphRange(for: NSRange(location: min(index, ns.length), length: 0))
        let names = ImageRefs.regex.matches(in: string, range: para).compactMap {
            ImageRefs.localName(ns.substring(with: $0.range(at: 2)))
        }
        var items: [NSMenuItem] = []
        for name in names {
            let item = NSMenuItem(title: names.count > 1 ? "Rename Image “\(name)”…" : "Rename Image…",
                                  action: #selector(renameImageItem(_:)), keyEquivalent: "")
            item.representedObject = name
            item.target = self
            items.append(item)
        }
        let insert = NSMenuItem(title: "Insert Image…", action: #selector(insertImage(_:)), keyEquivalent: "")
        insert.target = self
        items.append(insert)
        items.append(.separator())
        for (i, item) in items.enumerated() { menu.insertItem(item, at: i) }
        return menu
    }

    @objc private func renameImageItem(_ sender: NSMenuItem) {
        if let name = sender.representedObject as? String { onRenameImage?(name) }
    }

    // MARK: - Links

    /// The link under a mouse event, if a click there should open it: always
    /// with ⌘, otherwise only where the markup is hidden (not on the caret's line).
    private func clickableLink(for event: NSEvent) -> URL? {
        guard let lm = layoutManager, let tc = textContainer, let ts = textStorage, ts.length > 0 else { return nil }
        var point = convert(event.locationInWindow, from: nil)
        point.x -= textContainerOrigin.x
        point.y -= textContainerOrigin.y
        let glyph = lm.glyphIndex(for: point, in: tc)
        guard lm.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: tc).contains(point) else { return nil }
        let index = lm.characterIndexForGlyph(at: glyph)
        guard index < ts.length, let url = ts.attribute(.outlinerLink, at: index, effectiveRange: nil) as? URL else { return nil }
        if event.modifierFlags.contains(.command) { return url }
        let ns = string as NSString
        let caretPara = ns.paragraphRange(for: NSRange(location: min(selectedRange().location, ns.length), length: 0))
        return NSLocationInRange(index, caretPara) && isEditable ? nil : url
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 1, let url = clickableLink(for: event) {
            NSWorkspace.shared.open(url)
            return
        }
        super.mouseDown(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        if clickableLink(for: event) != nil { NSCursor.pointingHand.set() }
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        guard let window else { return }
        let fake = NSEvent.mouseEvent(with: .mouseMoved, location: window.mouseLocationOutsideOfEventStream,
                                      modifierFlags: event.modifierFlags, timestamp: event.timestamp,
                                      windowNumber: window.windowNumber, context: nil,
                                      eventNumber: 0, clickCount: 0, pressure: 0)
        if let fake { mouseMoved(with: fake) }
    }

    override func cancelOperation(_ sender: Any?) {
        if let onEscape { onEscape() } else { super.cancelOperation(sender) }
    }

    // MARK: - Inline formatting

    @objc func formatBold(_ sender: Any?) { toggleInline("**", name: "Bold") }
    @objc func formatItalic(_ sender: Any?) { toggleInline("*", name: "Italic") }
    @objc func formatStrikethrough(_ sender: Any?) { toggleInline("~~", name: "Strikethrough") }
    @objc func formatInlineCode(_ sender: Any?) { toggleInline("`", name: "Code") }

    @objc func formatLink(_ sender: Any?) {
        let sel = trimmedSelection()
        let text = (string as NSString).substring(with: sel)
        if text.hasPrefix("http://") || text.hasPrefix("https://") {
            replace(sel, with: "[](\(text))", select: NSRange(location: sel.location + 1, length: 0), name: "Link")
        } else {
            let url = "https://"
            let new = "[\(text)](\(url))"
            let urlStart = sel.location + 1 + text.utf16.count + 2
            replace(sel, with: new, select: NSRange(location: urlStart, length: url.utf16.count), name: "Link")
        }
    }

    private func trimmedSelection() -> NSRange {
        let ns = string as NSString
        var sel = selectedRange()
        while sel.length > 0, let c = ns.substring(with: NSRange(location: sel.location, length: 1)).first, c.isWhitespace {
            sel.location += 1; sel.length -= 1
        }
        while sel.length > 0, let c = ns.substring(with: NSRange(location: NSMaxRange(sel) - 1, length: 1)).first, c.isWhitespace {
            sel.length -= 1
        }
        return sel
    }

    private func toggleInline(_ m: String, name: String) {
        let ns = string as NSString
        let ml = m.utf16.count
        var sel = trimmedSelection()

        if sel.length == 0 {
            let word = selectionRange(forProposedRange: sel, granularity: .selectByWord)
            let wordText = word.length > 0 ? ns.substring(with: word) : ""
            if wordText.rangeOfCharacter(from: .alphanumerics) != nil {
                sel = word
            } else {
                replace(sel, with: m + m, select: NSRange(location: sel.location + ml, length: 0), name: name)
                return
            }
        }
        let selected = ns.substring(with: sel)

        // Markers inside the selection: "**word**" selected.
        if selected.hasPrefix(m), selected.hasSuffix(m), selected.utf16.count >= 2 * ml {
            let inner = (selected as NSString).substring(with: NSRange(location: ml, length: selected.utf16.count - 2 * ml))
            replace(sel, with: inner, select: NSRange(location: sel.location, length: inner.utf16.count), name: name)
            return
        }

        // Markers around the selection.
        let ch = (m as NSString).character(at: 0)
        var before = 0, after = 0
        while sel.location - before - 1 >= 0, ns.character(at: sel.location - before - 1) == ch { before += 1 }
        while NSMaxRange(sel) + after < ns.length, ns.character(at: NSMaxRange(sel) + after) == ch { after += 1 }
        let run = min(before, after)
        let present: Bool
        switch m {
        case "*": present = run == 1 || run >= 3
        case "`": present = run >= 1
        default: present = run >= ml
        }
        if present {
            let outer = NSRange(location: sel.location - ml, length: sel.length + 2 * ml)
            replace(outer, with: selected, select: NSRange(location: outer.location, length: sel.length), name: name)
        } else {
            replace(sel, with: m + selected + m, select: NSRange(location: sel.location + ml, length: sel.length), name: name)
        }
    }

    // MARK: - Line formatting

    private static let linePrefix = try! NSRegularExpression(pattern: #"^(\s*)(#{1,6}\s+|>\s?|[-*+]\s+\[[ xX]\]\s+|[-*+]\s+|\d+[.)]\s+)"#)
    private static let listPrefix = try! NSRegularExpression(pattern: #"^(\s*)([-*+] \[[ xX]\] |[-*+] |(\d+)([.)]) |> )"#)

    @objc func formatHeading(_ sender: Any?) {
        let level = (sender as? NSMenuItem)?.tag ?? 0
        let hashes = level > 0 ? String(repeating: "#", count: level) + " " : ""
        transformLines(name: level > 0 ? "Heading \(level)" : "Body Text") { line, _ in
            let (indent, rest) = Self.split(line)
            return indent + hashes + rest
        }
    }

    @objc func formatBulletList(_ sender: Any?) { toggleLinePrefix(name: "Bulleted List", { _ in "- " }, isMatch: { $0.hasPrefix("- ") && !$0.hasPrefix("- [") }) }
    @objc func formatTaskList(_ sender: Any?) { toggleLinePrefix(name: "Task List", { _ in "- [ ] " }, isMatch: { $0.hasPrefix("- [") }) }
    @objc func formatQuote(_ sender: Any?) { toggleLinePrefix(name: "Quote", { _ in "> " }, isMatch: { $0.hasPrefix(">") }) }
    @objc func formatNumberedList(_ sender: Any?) {
        toggleLinePrefix(name: "Numbered List", { "\($0 + 1). " }, isMatch: { $0.first?.isNumber == true })
    }

    @objc func formatCodeBlock(_ sender: Any?) {
        let ns = string as NSString
        var range = ns.lineRange(for: selectedRange())
        var block = ns.substring(with: range)
        if block.hasSuffix("\n") { block.removeLast(); range.length -= 1 }
        let new = "```\n" + block + "\n```"
        replace(range, with: new, select: NSRange(location: range.location + 4, length: block.utf16.count), name: "Code Block")
    }

    /// Splits off indentation and any existing block prefix.
    private static func split(_ line: String) -> (indent: String, rest: String) {
        let ns = line as NSString
        guard let m = linePrefix.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else {
            let indent = String(line.prefix { $0 == " " || $0 == "\t" })
            return (indent, String(line.dropFirst(indent.count)))
        }
        return (ns.substring(with: m.range(at: 1)), ns.substring(from: NSMaxRange(m.range)))
    }

    private func toggleLinePrefix(name: String, _ prefix: @escaping (Int) -> String, isMatch: @escaping (String) -> Bool) {
        let ns = string as NSString
        let lines = ns.substring(with: ns.lineRange(for: selectedRange())).components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let allHave = !lines.isEmpty && lines.allSatisfy { isMatch($0.trimmingCharacters(in: .whitespaces)) }
        var n = 0
        transformLines(name: name) { line, _ in
            if line.trimmingCharacters(in: .whitespaces).isEmpty { return line }
            let (indent, rest) = Self.split(line)
            if allHave { return indent + rest }
            defer { n += 1 }
            return indent + prefix(n) + rest
        }
    }

    private func transformLines(name: String, _ f: (String, Int) -> String) {
        let ns = string as NSString
        let sel = selectedRange()
        var range = ns.lineRange(for: sel)
        var block = ns.substring(with: range)
        if block.hasSuffix("\n") { block.removeLast(); range.length -= 1 }
        let new = block.components(separatedBy: "\n").enumerated().map { f($1, $0) }.joined(separator: "\n")
        let newLength = new.utf16.count
        let select = sel.length == 0 && !new.contains("\n")
            ? NSRange(location: range.location + newLength, length: 0)
            : NSRange(location: range.location, length: newLength)
        replace(range, with: new, select: select, name: name)
    }

    // MARK: - Lists: continue on Return, indent with Tab

    override func insertNewline(_ sender: Any?) {
        let ns = string as NSString
        let sel = selectedRange()
        var line = ns.lineRange(for: NSRange(location: sel.location, length: 0))
        if NSMaxRange(line) > line.location, ns.character(at: NSMaxRange(line) - 1) == 10 { line.length -= 1 }
        let text = ns.substring(with: line)
        guard sel.length == 0, line.location > 0,
              let m = Self.listPrefix.firstMatch(in: text, range: NSRange(location: 0, length: line.length)),
              sel.location >= line.location + m.range.length else {
            super.insertNewline(sender)
            return
        }
        let rest = (text as NSString).substring(from: m.range.length)
        if rest.trimmingCharacters(in: .whitespaces).isEmpty {
            // Empty item: end the list.
            replace(line, with: "", select: NSRange(location: line.location, length: 0), name: "Typing")
            return
        }
        let t = text as NSString
        let indent = t.substring(with: m.range(at: 1))
        var marker = t.substring(with: m.range(at: 2))
        if m.range(at: 3).location != NSNotFound, let n = Int(t.substring(with: m.range(at: 3))) {
            marker = "\(n + 1)" + t.substring(with: m.range(at: 4)) + " "
        } else if marker.hasPrefix("- [") || marker.hasPrefix("* [") || marker.hasPrefix("+ [") {
            marker = String(marker.prefix(1)) + " [ ] "
        }
        insertText("\n" + indent + marker, replacementRange: sel)
    }

    override func insertTab(_ sender: Any?) {
        guard let line = currentListLine() else { super.insertTab(sender); return }
        let sel = selectedRange()
        replace(NSRange(location: line.location, length: 0), with: "    ",
                select: NSRange(location: sel.location + 4, length: sel.length), name: "Indent")
    }

    override func insertBacktab(_ sender: Any?) {
        guard let line = currentListLine() else { super.insertBacktab(sender); return }
        let ns = string as NSString
        var n = 0
        while n < 4, line.location + n < ns.length, ns.character(at: line.location + n) == 32 { n += 1 }
        guard n > 0 else { return }
        let sel = selectedRange()
        replace(NSRange(location: line.location, length: n), with: "",
                select: NSRange(location: max(line.location, sel.location - n), length: sel.length), name: "Outdent")
    }

    private func currentListLine() -> NSRange? {
        let ns = string as NSString
        let line = ns.lineRange(for: NSRange(location: selectedRange().location, length: 0))
        let text = ns.substring(with: line)
        guard line.location > 0,
              Self.listPrefix.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
        else { return nil }
        return line
    }

    // MARK: - Undoable replace

    func replace(_ range: NSRange, with s: String, select: NSRange, name: String) {
        guard shouldChangeText(in: range, replacementString: s) else { return }
        textStorage?.replaceCharacters(in: range, with: s)
        didChangeText()
        undoManager?.setActionName(name)
        setSelectedRange(select)
        scrollRangeToVisible(select)
    }
}
