import AppKit

protocol EditorDelegate: AnyObject {
    func editor(_ editor: EditorViewController, didRename node: OutlineNode)
    func editor(_ editor: EditorViewController, didSave node: OutlineNode)
    func editorRequestsNavigatorFocus(_ editor: EditorViewController)
}

final class EditorViewController: NSViewController, NSTextViewDelegate {
    weak var delegate: EditorDelegate?
    var store: DocumentStore?
    private(set) var node: OutlineNode?

    let textView = MarkdownTextView(usingTextLayoutManager: false)
    private let styler = MarkdownStyler()
    private let statusLabel = NSTextField(labelWithString: "")
    private let placeholder = NSTextField(labelWithString: "")
    private var scrollView: NSScrollView!

    private var dirty = false
    private var lastSaved = ""
    private var saveTimer: Timer?
    private var revealRange = NSRange(location: NSNotFound, length: 0)

    // MARK: - View

    override func loadView() {
        let root = NSView()

        scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        let tv = textView
        tv.minSize = NSSize(width: 0, height: 0)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.textContainer?.containerSize = NSSize(width: 500, height: CGFloat.greatestFiniteMagnitude)
        tv.textContainerInset = NSSize(width: 32, height: 28)
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isContinuousSpellCheckingEnabled = true
        tv.drawsBackground = true
        tv.backgroundColor = .textBackgroundColor
        tv.insertionPointColor = .controlAccentColor
        tv.typingAttributes = styler.baseAttributes
        tv.layoutManager?.allowsNonContiguousLayout = true
        tv.delegate = self
        tv.onEscape = { [weak self] in
            guard let self else { return }
            self.delegate?.editorRequestsNavigatorFocus(self)
        }
        scrollView.documentView = tv

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingMiddle
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        let statusBar = NSView()
        statusBar.translatesAutoresizingMaskIntoConstraints = false
        statusBar.addSubview(statusLabel)
        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false

        placeholder.font = .systemFont(ofSize: 15)
        placeholder.textColor = .tertiaryLabelColor
        placeholder.alignment = .center
        placeholder.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(scrollView)
        root.addSubview(divider)
        root.addSubview(statusBar)
        root.addSubview(placeholder)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: root.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: divider.topAnchor),
            divider.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            divider.bottomAnchor.constraint(equalTo: statusBar.topAnchor),
            statusBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            statusBar.heightAnchor.constraint(equalToConstant: 24),
            statusLabel.leadingAnchor.constraint(equalTo: statusBar.leadingAnchor, constant: 12),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: statusBar.trailingAnchor, constant: -12),
            statusLabel.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            placeholder.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            placeholder.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            root.widthAnchor.constraint(greaterThanOrEqualToConstant: 360),
        ])
        view = root
        showEmptyState()
    }

    // MARK: - Showing documents

    func show(_ newNode: OutlineNode?) {
        if newNode === node { return }
        saveNow()
        node = newNode
        loadText(keepSelection: false)
    }

    /// Re-reads the current document from disk (after a move/rename changed it).
    func reloadIfShowing(_ n: OutlineNode) {
        guard let node, node === n || n.isAncestor(of: node) else { return }
        if node === n { loadText(keepSelection: true) } else { updateStatus() }
    }

    /// The tree was rebuilt from disk; point at the new node object for our document.
    func rebind(to newNode: OutlineNode) {
        node = newNode
        if !dirty, let store {
            let disk = store.read(newNode)
            if disk != lastSaved && disk != textView.string { loadText(keepSelection: true) }
        }
        updateStatus()
    }

    /// The document vanished on disk; drop it without writing it back.
    func detach() {
        saveTimer?.invalidate()
        dirty = false
        node = nil
        loadText(keepSelection: false)
    }

    private func loadText(keepSelection: Bool) {
        guard let node, let store else { showEmptyState(); return }
        placeholder.isHidden = true
        textView.isEditable = true
        textView.isSelectable = true

        var text = store.read(node)
        var needsWrite = false
        if text.isEmpty {
            text = "# \(node.title)\n\n"
        } else if DocumentStore.fileTitle(of: text) != node.title {
            // The file was renamed: the file name wins.
            text = DocumentStore.replacingFirstLine(in: text, with: "# \(node.title)")
            needsWrite = true
        }
        let sel = textView.selectedRange()
        textView.string = text
        textView.undoManager?.removeAllActions(withTarget: textView.textStorage as Any)
        textView.undoManager?.removeAllActions()
        lastSaved = text
        dirty = false
        if needsWrite { try? store.write(text, to: node) }

        if keepSelection {
            let len = (text as NSString).length
            textView.setSelectedRange(NSRange(location: min(sel.location, len), length: 0))
        } else {
            textView.setSelectedRange(NSRange(location: (DocumentStore.firstLine(of: text) as NSString).length, length: 0))
            textView.scroll(.zero)
        }
        restyle(full: true)
        updateStatus()
    }

    private func showEmptyState() {
        textView.string = ""
        textView.isEditable = false
        textView.isSelectable = false
        placeholder.stringValue = store?.root.children.isEmpty == false
            ? "Select a document"
            : "No documents yet. Press ⌘N to create one."
        placeholder.isHidden = false
        statusLabel.stringValue = store.map { $0.root.childrenFolderURL.path } ?? ""
    }

    func updateStatus(warning: String? = nil) {
        guard let node else { return }
        if let warning {
            statusLabel.stringValue = "⚠︎ " + warning
            statusLabel.textColor = .systemOrange
            return
        }
        statusLabel.textColor = .secondaryLabelColor
        let words = textView.string.split { $0.isWhitespace || $0.isNewline }.count
        statusLabel.stringValue = "\(node.pathComponents.joined(separator: " › "))   ·   \(words) words"
    }

    /// Puts the caret into the title and selects it (after creating a document).
    func focusTitle() {
        guard node != nil else { return }
        view.window?.makeFirstResponder(textView)
        let first = DocumentStore.firstLine(of: textView.string) as NSString
        var start = 0
        while start < first.length, [35, 32].contains(first.character(at: start)) { start += 1 } // '#', ' '
        textView.setSelectedRange(NSRange(location: start, length: first.length - start))
    }

    func focus() {
        guard node != nil else { return }
        view.window?.makeFirstResponder(textView)
    }

    // MARK: - Saving

    func saveNow() {
        saveTimer?.invalidate()
        saveTimer = nil
        guard let node, let store, dirty else { return }
        let text = textView.string
        do {
            try store.write(text, to: node)
            lastSaved = text
            dirty = false
        } catch {
            updateStatus(warning: "Could not save: \(error.localizedDescription)")
            return
        }

        // The first line is the title: keep file and folder names in step.
        let newTitle = DocumentStore.fileTitle(of: text)
        var warning: String?
        if !newTitle.isEmpty, newTitle != node.title {
            do {
                try store.rename(node, to: newTitle, uniquify: false)
                delegate?.editor(self, didRename: node)
            } catch {
                warning = "\(error.localizedDescription) The file keeps the name “\(node.title)”."
            }
        }
        updateStatus(warning: warning)
        delegate?.editor(self, didSave: node)
    }

    private func scheduleSave() {
        saveTimer?.invalidate()
        saveTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: false) { [weak self] _ in
            self?.saveNow()
        }
    }

    // MARK: - NSTextViewDelegate

    func textDidChange(_ notification: Notification) {
        dirty = true
        restyle(full: true)
        scheduleSave()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard let ts = textView.textStorage else { return }
        if ts.editedMask.rawValue != 0 {
            DispatchQueue.main.async { [weak self] in self?.restyle(full: false) }
        } else {
            restyle(full: false)
        }
    }

    /// Restyles everything, or only the paragraphs whose markup visibility changed.
    private func restyle(full: Bool) {
        guard let ts = textView.textStorage else { return }
        let ns = textView.string as NSString
        let sel = textView.selectedRange()
        guard NSMaxRange(sel) <= ns.length else { return }
        let reveal = ns.paragraphRange(for: sel)
        if full {
            styler.style(ts, reveal: reveal)
        } else if reveal != revealRange {
            if revealRange.location != NSNotFound, NSMaxRange(revealRange) <= ns.length {
                styler.style(ts, reveal: reveal, target: revealRange)
            }
            styler.style(ts, reveal: reveal, target: reveal)
        }
        revealRange = reveal
        textView.typingAttributes = styler.baseAttributes
    }
}
