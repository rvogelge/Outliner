import AppKit

/// Sheet: pick Apple Notes folders and where to put them, then fetch the notes.
final class ImportNotesController: NSWindowController, NSOutlineViewDataSource, NSOutlineViewDelegate {
    /// Called on the main queue with the chosen folders, their notes and whether
    /// to import into the selected document (true) or the top level (false).
    var onImport: (([NotesFolder], [String: [ImportedNote]], Bool) -> Void)?
    var onCancel: (() -> Void)?

    private var accounts: [NotesFolder] = []
    private let selectedTitle: String?

    private let outline = NSOutlineView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let targetPopup = NSPopUpButton()
    private let importButton = NSButton(title: "Import", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)

    init(selectedTitle: String?) {
        self.selectedTitle = selectedTitle
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 480),
                              styleMask: [.titled], backing: .buffered, defer: false)
        super.init(window: window)
        buildUI()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func buildUI() {
        guard let window else { return }
        let heading = NSTextField(labelWithString: "Import from Apple Notes")
        heading.font = .systemFont(ofSize: 15, weight: .semibold)
        let info = NSTextField(wrappingLabelWithString:
            "Each Notes folder becomes a document, and its notes become documents inside it. Locked notes are skipped and images are not imported.")
        info.font = .systemFont(ofSize: 12)
        info.textColor = .secondaryLabelColor

        let column = NSTableColumn(identifier: .init("folder"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.dataSource = self
        outline.delegate = self
        outline.rowSizeStyle = .default
        outline.style = .inset
        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        let targetLabel = NSTextField(labelWithString: "Import into:")
        targetPopup.addItem(withTitle: "Top level of the outline")
        if let selectedTitle {
            targetPopup.addItem(withTitle: "Inside “\(selectedTitle)”")
        }
        let targetRow = NSStackView(views: [targetLabel, targetPopup])
        targetRow.spacing = 8

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        cancelButton.target = self
        cancelButton.action = #selector(cancel(_:))
        cancelButton.keyEquivalent = "\u{1b}"
        importButton.target = self
        importButton.action = #selector(startImport(_:))
        importButton.keyEquivalent = "\r"
        importButton.isEnabled = false
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let bottom = NSStackView(views: [spinner, statusLabel, spacer, cancelButton, importButton])
        bottom.spacing = 8

        let stack = NSStackView(views: [heading, info, scroll, targetRow, bottom])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            info.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            scroll.widthAnchor.constraint(equalTo: info.widthAnchor),
            scroll.heightAnchor.constraint(equalToConstant: 260),
            bottom.widthAnchor.constraint(equalTo: info.widthAnchor),
            content.widthAnchor.constraint(equalToConstant: 520),
        ])
        window.contentView = content
    }

    // MARK: Phases

    /// Reads the folder list from Notes (this may show the Automation prompt).
    func loadFolders() {
        setBusy("Reading folders from Notes…")
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try NotesImporter.listFolders() }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.spinner.stopAnimation(nil)
                switch result {
                case .success(let accounts):
                    self.accounts = accounts
                    self.outline.reloadData()
                    self.outline.expandItem(nil, expandChildren: true)
                    self.updateSummary()
                case .failure(let error):
                    self.showError(error)
                }
            }
        }
    }

    @objc private func startImport(_ sender: Any?) {
        let ids = accounts.flatMap(\.checkedFolderIDs)
        guard !ids.isEmpty else { NSSound.beep(); return }
        let intoSelected = targetPopup.indexOfSelectedItem == 1
        outline.isEnabled = false
        targetPopup.isEnabled = false
        importButton.isEnabled = false
        setBusy("Reading notes from \(ids.count) folder\(ids.count == 1 ? "" : "s")…")
        let accounts = self.accounts
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try NotesImporter.fetchNotes(folderIDs: ids) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.spinner.stopAnimation(nil)
                switch result {
                case .success(let notes):
                    self.onImport?(accounts, notes, intoSelected)
                case .failure(let error):
                    self.showError(error)
                    self.outline.isEnabled = true
                    self.targetPopup.isEnabled = true
                    self.updateSummary()
                }
            }
        }
    }

    @objc private func cancel(_ sender: Any?) { onCancel?() }

    private func setBusy(_ message: String) {
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.stringValue = message
        spinner.startAnimation(nil)
    }

    private func showError(_ error: Error) {
        statusLabel.textColor = .systemRed
        statusLabel.stringValue = error.localizedDescription
        statusLabel.toolTip = error.localizedDescription
        statusLabel.lineBreakMode = .byWordWrapping
        statusLabel.maximumNumberOfLines = 3
    }

    private func updateSummary() {
        func count(_ f: NotesFolder) -> (folders: Int, notes: Int) {
            var r = (folders: 0, notes: 0)
            if f.checked && !f.isAccount { r = (1, f.noteCount) }
            for c in f.children { let x = count(c); r.folders += x.folders; r.notes += x.notes }
            return r
        }
        let total = accounts.map(count).reduce((folders: 0, notes: 0)) { ($0.folders + $1.folders, $0.notes + $1.notes) }
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.stringValue = accounts.isEmpty
            ? "No folders found in Notes."
            : "\(total.notes) notes in \(total.folders) folders selected"
        importButton.isEnabled = total.folders > 0
    }

    // MARK: Outline

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? NotesFolder)?.children.count ?? accounts.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? NotesFolder)?.children[index] ?? accounts[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        !((item as? NotesFolder)?.children.isEmpty ?? true)
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let folder = item as? NotesFolder else { return nil }
        let title = folder.isAccount ? folder.name : "\(folder.name)  (\(folder.noteCount))"
        let box = NSButton(checkboxWithTitle: title, target: self, action: #selector(toggle(_:)))
        box.state = folder.isAccount
            ? (folder.children.allSatisfy(\.checked) ? .on : folder.children.contains(where: \.checked) ? .mixed : .off)
            : (folder.checked ? .on : .off)
        box.allowsMixedState = false
        if folder.isAccount { box.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold) }
        return box
    }

    @objc private func toggle(_ sender: NSButton) {
        let row = outline.row(for: sender)
        guard row >= 0, let folder = outline.item(atRow: row) as? NotesFolder else { return }
        folder.setChecked(sender.state == .on)
        outline.reloadData()
        outline.expandItem(nil, expandChildren: true)
        updateSummary()
    }
}
