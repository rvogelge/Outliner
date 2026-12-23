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
    private let showWindowButton = NSButton(title: "Show Window", target: nil, action: nil)
    /// True for documents that are being edited in a separate window (the main editor then shows a note).
    var isOpenElsewhere: ((OutlineNode) -> Bool)?
    /// Brings the separate window of the document to the front.
    var onShowElsewhere: ((OutlineNode) -> Void)?
    private var showingElsewhereNote = false
    private var scrollView: NSScrollView!
    private let card = CardView()
    private let statusDivider = NSBox()
    private var classicConstraints: [NSLayoutConstraint] = []
    private var modernConstraints: [NSLayoutConstraint] = []

    private var dirty = false
    private var lastSaved = ""
    private var saveTimer: Timer?
    private var revealRange = NSRange(location: NSNotFound, length: 0)

    // MARK: - View

    override func loadView() {
        let root = ThemedBackgroundView(kind: .canvas)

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
        tv.onInsertImages = { [weak self] sources, index in self?.insertImages(sources, at: index) }
        tv.onChooseImages = { [weak self] in self?.chooseImages() }
        tv.onRenameImage = { [weak self] name in self?.renameImage(name) }
        scrollView.documentView = tv
        card.translatesAutoresizingMaskIntoConstraints = false
        card.content.addSubview(scrollView)

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = statusColor
        statusLabel.lineBreakMode = .byTruncatingMiddle
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        let statusBar = NSView()
        statusBar.translatesAutoresizingMaskIntoConstraints = false
        statusBar.addSubview(statusLabel)
        let divider = statusDivider
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false

        placeholder.font = .systemFont(ofSize: 15)
        placeholder.textColor = .tertiaryLabelColor
        placeholder.alignment = .center
        placeholder.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(card)
        root.addSubview(divider)
        root.addSubview(statusBar)
        root.addSubview(placeholder)
        showWindowButton.bezelStyle = .push
        showWindowButton.target = self
        showWindowButton.action = #selector(showElsewhere(_:))
        showWindowButton.isHidden = true
        showWindowButton.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(showWindowButton)

        // Classic: the text fills the area. Modern: a raised sheet with a margin.
        classicConstraints = [
            card.topAnchor.constraint(equalTo: root.topAnchor),
            card.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            card.bottomAnchor.constraint(equalTo: divider.topAnchor),
        ]
        modernConstraints = [
            card.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: 10),
            card.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            card.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            card.bottomAnchor.constraint(equalTo: divider.topAnchor, constant: -4),
        ]
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: card.content.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: card.content.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: card.content.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: card.content.bottomAnchor),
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
            placeholder.widthAnchor.constraint(lessThanOrEqualTo: scrollView.widthAnchor, constant: -40),
            showWindowButton.centerXAnchor.constraint(equalTo: placeholder.centerXAnchor),
            showWindowButton.topAnchor.constraint(equalTo: placeholder.bottomAnchor, constant: 12),
            root.widthAnchor.constraint(greaterThanOrEqualToConstant: 360),
        ])
        view = root
        applyDesign()
        NotificationCenter.default.addObserver(self, selector: #selector(applyDesign),
                                               name: .interfaceDesignChanged, object: nil)
        showEmptyState()
    }

    private var statusColor: NSColor { InterfaceDesign.isModern ? Theme.inkSecondary : .secondaryLabelColor }

    @objc private func applyDesign() {
        let modern = InterfaceDesign.isModern
        NSLayoutConstraint.deactivate(modern ? classicConstraints : modernConstraints)
        NSLayoutConstraint.activate(modern ? modernConstraints : classicConstraints)
        card.isRaised = modern
        let background = modern ? Theme.paper : NSColor.textBackgroundColor
        scrollView.backgroundColor = background
        textView.backgroundColor = background
        textView.insertionPointColor = modern ? Theme.accent : .controlAccentColor
        statusDivider.isHidden = modern
        if statusLabel.textColor != .systemOrange { statusLabel.textColor = statusColor }
        view.needsDisplay = true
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

    /// Shows the current document again (e.g. after its separate window opened or closed).
    func reload() {
        saveNow()
        loadText(keepSelection: true)
    }

    @objc private func showElsewhere(_ sender: Any?) {
        if let node { onShowElsewhere?(node) }
    }

    /// The document is edited in its own window: show a note instead of the text.
    private func showOpenElsewhereNote(_ node: OutlineNode) {
        showingElsewhereNote = true
        textView.string = ""
        textView.isEditable = false
        textView.isSelectable = false
        placeholder.stringValue = "“\(node.title)” is open in its own window."
        placeholder.isHidden = false
        showWindowButton.isHidden = false
        lastSaved = ""
        dirty = false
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
        showingElsewhereNote = false
        showWindowButton.isHidden = true
        guard let node, let store else { showEmptyState(); return }
        if isOpenElsewhere?(node) == true { showOpenElsewhereNote(node); return }
        placeholder.isHidden = true
        textView.isEditable = true
        textView.isSelectable = true

        var text = store.read(node)
        var needsWrite = false
        if text.isEmpty {
            text = "# \(node.title)\n\n"
        } else if DocumentStore.fileTitle(of: text) != node.title {
            // The file was renamed: the file name wins.
            text = DocumentStore.withTitleLine(text, title: node.title)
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

    /// A short note in the status bar (not a warning).
    func updateStatus(info: String) {
        statusLabel.textColor = statusColor
        statusLabel.stringValue = info
    }

    func updateStatus(warning: String? = nil) {
        guard let node else { return }
        if let warning {
            statusLabel.stringValue = "⚠︎ " + warning
            statusLabel.textColor = .systemOrange
            return
        }
        statusLabel.textColor = statusColor
        if showingElsewhereNote {
            statusLabel.stringValue = node.pathComponents.joined(separator: " › ")
            return
        }
        let words = textView.string.split { $0.isWhitespace || $0.isNewline }.count
        statusLabel.stringValue = "\(node.pathComponents.joined(separator: " › "))   ·   \(words) words"
    }

    /// Puts the caret into the title and selects it (after creating a document).
    func focusTitle() {
        guard node != nil, !showingElsewhereNote else { return }
        view.window?.makeFirstResponder(textView)
        let first = DocumentStore.firstLine(of: textView.string) as NSString
        var start = 0
        while start < first.length, [35, 32].contains(first.character(at: start)) { start += 1 } // '#', ' '
        textView.setSelectedRange(NSRange(location: start, length: first.length - start))
    }

    func focus() {
        guard node != nil, !showingElsewhereNote else { return }
        view.window?.makeFirstResponder(textView)
    }

    // MARK: - Saving

    func saveNow() {
        saveTimer?.invalidate()
        saveTimer = nil
        guard let node, let store, dirty, !showingElsewhereNote else { return }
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

    // MARK: - Search highlight

    /// Scrolls to the first place one of the words occurs and flashes it.
    func highlight(terms: [String]) {
        guard !terms.isEmpty else { return }
        let ns = textView.string as NSString
        let options: NSString.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        let title = (DocumentStore.firstLine(of: textView.string) as NSString).length
        let ranges = terms.compactMap { term -> NSRange? in
            let body = NSRange(location: min(title, ns.length), length: ns.length - min(title, ns.length))
            let r = ns.range(of: term, options: options, range: body)
            return r.location != NSNotFound ? r : nil
        }
        guard let first = ranges.min(by: { $0.location < $1.location }) else { return }
        textView.scrollRangeToVisible(first)
        DispatchQueue.main.async { self.textView.showFindIndicator(for: first) }
    }

    // MARK: - Tags

    /// Adds `#tag` to the tag line below the title (creating that line if needed).
    func addTag(_ tag: String) {
        guard node != nil, textView.isEditable else { NSSound.beep(); return }
        let text = textView.string
        guard !Tags.extract(from: text).contains(tag) else { return }
        let ns = text as NSString
        let titleLine = ns.lineRange(for: NSRange(location: 0, length: 0))
        if NSMaxRange(titleLine) < ns.length {
            var second = ns.lineRange(for: NSRange(location: NSMaxRange(titleLine), length: 0))
            if second.length > 0, ns.character(at: NSMaxRange(second) - 1) == 10 { second.length -= 1 }
            if Tags.isTagLine(ns.substring(with: second)) {
                let end = NSRange(location: NSMaxRange(second), length: 0)
                textView.replace(end, with: " #" + tag, select: NSRange(location: end.location + tag.utf16.count + 2, length: 0), name: "Add Tag")
                saveNow()
                return
            }
        }
        let insertAt = NSMaxRange(titleLine)
        let hasNewline = insertAt > 0 && ns.character(at: insertAt - 1) == 10
        let insertion = (hasNewline ? "" : "\n") + "#" + tag + "\n"
        textView.replace(NSRange(location: insertAt, length: 0), with: insertion,
                         select: NSRange(location: insertAt + (insertion as NSString).length - 1, length: 0), name: "Add Tag")
        saveNow()
    }

    func removeTag(_ tag: String) {
        guard node != nil, textView.isEditable else { return }
        let text = textView.string
        let updated = Tags.replacing(tag, with: nil, in: text)
        guard updated != text else { return }
        let sel = textView.selectedRange()
        textView.replace(NSRange(location: 0, length: (text as NSString).length), with: updated,
                         select: NSRange(location: min(sel.location, (updated as NSString).length), length: 0), name: "Remove Tag")
        saveNow()
    }

    /// Current tags of the open document (from the text, including unsaved edits).
    var currentTags: Set<String> { node == nil || showingElsewhereNote ? [] : Tags.extract(from: textView.string) }

    /// The document, when this editor shows its text (not the note about a separate window).
    var editableNode: OutlineNode? { showingElsewhereNote ? nil : node }

    // MARK: - Images

    private var imageWidth: CGFloat {
        let available = textView.bounds.width - 2 * textView.textContainerInset.width
            - 2 * (textView.textContainer?.lineFragmentPadding ?? 5)
        return max(120, min(640, available))
    }
    private var lastLayoutWidth: CGFloat = 0

    override func viewDidLayout() {
        super.viewDidLayout()
        let width = textView.bounds.width
        if abs(width - lastLayoutWidth) > 16, node != nil {
            lastLayoutWidth = width
            restyle(full: true)
        }
    }

    func chooseImages() {
        guard node != nil, let window = view.window else { NSSound.beep(); return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.message = "Choose images to insert at the cursor."
        panel.prompt = "Insert"
        let index = textView.selectedRange().location
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK else { return }
            self?.insertImages(panel.urls.map { .file($0) }, at: index)
        }
    }

    /// Saves the images next to the document and inserts Markdown references at `index`.
    func insertImages(_ sources: [ImageSource], at index: Int) {
        guard let node, textView.isEditable else { NSSound.beep(); return }
        let folder = node.containerURL
        var inserted: [String] = []
        var remaining = sources

        func finish() {
            guard !inserted.isEmpty else { return }
            insertMarkdown(inserted.map(ImageRefs.markdown(for:)).joined(separator: "\n"), at: index)
        }

        func next() {
            guard !remaining.isEmpty else { finish(); return }
            let source = remaining.removeFirst()
            resolve(source) { [weak self] resolved in
                guard let self, let resolved else { next(); return }
                self.askForName(suggested: resolved.name, ext: resolved.ext) { name in
                    guard let name else { next(); return }
                    let dest = ImageRefs.uniqueURL(in: folder, name: name, ext: resolved.ext)
                    do {
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        switch resolved.content {
                        case .file(let url): try FileManager.default.copyItem(at: url, to: dest)
                        case .data(let data): try data.write(to: dest)
                        }
                        self.store?.didMutate?()
                        inserted.append(dest.lastPathComponent)
                    } catch {
                        self.updateStatus(warning: "Could not save image: \(error.localizedDescription)")
                    }
                    next()
                }
            }
        }
        next()
    }

    private enum ResolvedContent { case file(URL), data(Data) }
    private struct Resolved { let name: String; let ext: String; let content: ResolvedContent }

    private func resolve(_ source: ImageSource, completion: @escaping (Resolved?) -> Void) {
        switch source {
        case .file(let url):
            completion(Resolved(name: url.deletingPathExtension().lastPathComponent,
                                ext: url.pathExtension.lowercased(), content: .file(url)))
        case .data(let data, let ext):
            completion(Resolved(name: Self.defaultImageName(), ext: ext, content: .data(data)))
        case .promise(let receiver):
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("OutlinerDrop-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
            var delivered = false
            receiver.receivePromisedFiles(atDestination: tmp, options: [:], operationQueue: .main) { url, error in
                guard !delivered else { return }
                delivered = true
                if error != nil || !ImageRefs.isImageFile(url) { completion(nil); return }
                completion(Resolved(name: url.deletingPathExtension().lastPathComponent,
                                    ext: url.pathExtension.lowercased(), content: .file(url)))
            }
        }
    }

    private static func defaultImageName() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Image \(f.string(from: Date()))"
    }

    private func askForName(suggested: String, ext: String, completion: @escaping (String?) -> Void) {
        let clean = ImageRefs.sanitizeName(suggested).isEmpty ? "Image" : ImageRefs.sanitizeName(suggested)
        guard Settings.askForImageName, let window = view.window else { completion(clean); return }
        let alert = NSAlert()
        alert.messageText = "Name the image"
        alert.informativeText = "It is saved as a .\(ext) file next to this document."
        let field = NSTextField(string: clean)
        field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Insert")
        alert.addButton(withTitle: "Skip")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don’t ask again (change in Settings)"
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { response in
            if alert.suppressionButton?.state == .on { Settings.askForImageName = false }
            guard response == .alertFirstButtonReturn else { completion(nil); return }
            let name = ImageRefs.sanitizeName(field.stringValue)
            completion(name.isEmpty ? clean : name)
        }
    }

    /// Inserts text on its own line(s) at `index`, undoably.
    private func insertMarkdown(_ markdown: String, at rawIndex: Int) {
        let ns = textView.string as NSString
        var index = min(max(rawIndex, 0), ns.length)
        // Never into the title line.
        let titleEnd = (DocumentStore.firstLine(of: textView.string) as NSString).length
        if index <= titleEnd { index = min(titleEnd + 1, ns.length) }
        var text = markdown
        if index > 0, ns.character(at: index - 1) != 10 { text = "\n" + text }
        if index < ns.length, ns.character(at: index) != 10 { text += "\n" }
        if index == ns.length, index > 0, ns.character(at: index - 1) != 10 { text = "\n" + markdown }
        textView.replace(NSRange(location: index, length: 0), with: text,
                         select: NSRange(location: index + (text as NSString).length, length: 0), name: "Insert Image")
        view.window?.makeFirstResponder(textView)
    }

    func renameImage(_ oldName: String) {
        guard let node, let window = view.window else { return }
        let folder = node.containerURL
        let ext = (oldName as NSString).pathExtension
        let alert = NSAlert()
        alert.messageText = "Rename image"
        alert.informativeText = "Links to it in the documents of this folder are updated."
        let field = NSTextField(string: (oldName as NSString).deletingPathExtension)
        field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            let base = ImageRefs.sanitizeName(field.stringValue)
            guard !base.isEmpty else { return }
            let newName = ext.isEmpty ? base : base + "." + ext
            guard newName != oldName else { return }
            let dest = folder.appendingPathComponent(newName)
            if FileManager.default.fileExists(atPath: dest.path), newName.lowercased() != oldName.lowercased() {
                self.updateStatus(warning: "An image named “\(newName)” already exists here.")
                return
            }
            self.saveNow()
            do {
                try self.store?.renameImage(oldName, to: newName, in: folder)
            } catch {
                self.updateStatus(warning: "Could not rename image: \(error.localizedDescription)")
                return
            }
            // Update this document undoably; other documents were updated on disk.
            let text = self.textView.string
            let updated = ImageRefs.renaming(oldName, to: newName, in: text)
            if updated != text {
                let sel = self.textView.selectedRange()
                self.textView.replace(NSRange(location: 0, length: (text as NSString).length), with: updated,
                                      select: NSRange(location: min(sel.location, (updated as NSString).length), length: 0),
                                      name: "Rename Image")
                self.saveNow()
            }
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
        styler.documentFolder = node?.containerURL
        styler.maxImageWidth = imageWidth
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
