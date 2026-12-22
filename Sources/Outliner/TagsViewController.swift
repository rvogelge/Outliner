import AppKit

protocol TagsDelegate: AnyObject {
    func tagsSelectionChanged(_ tags: Set<String>)
    func tagsRequestRename(_ tag: String)
    func tagsRequestDelete(_ tag: String)
}

/// "Tags" list below the navigator. Selecting tags filters the navigator.
final class TagsViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    weak var delegate: TagsDelegate?
    private(set) var tags: [(name: String, count: Int)] = []
    private let table = TagsTableView()
    private let clearButton = NSButton()
    private var updating = false

    var selectedTags: Set<String> {
        Set(table.selectedRowIndexes.compactMap { $0 < tags.count ? tags[$0].name : nil })
    }

    override func loadView() {
        let header = NSTextField(labelWithString: "Tags")
        header.font = .systemFont(ofSize: 11, weight: .semibold)
        header.textColor = .secondaryLabelColor

        clearButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Clear tag filter")
        clearButton.isBordered = false
        clearButton.contentTintColor = .secondaryLabelColor
        clearButton.toolTip = "Show all documents (Esc)"
        clearButton.target = self
        clearButton.action = #selector(clearSelection(_:))
        clearButton.isHidden = true

        let column = NSTableColumn(identifier: .init("tag"))
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .sourceList
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.dataSource = self
        table.delegate = self
        table.onEscape = { [weak self] in self?.clearSelection(nil) }
        let menu = NSMenu()
        menu.addItem(withTitle: "Rename Tag…", action: #selector(renameClicked(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Delete Tag…", action: #selector(deleteClicked(_:)), keyEquivalent: "").target = self
        table.menu = menu
        table.applyInterfaceDesign()
        NotificationCenter.default.addObserver(self, selector: #selector(designChanged), name: .interfaceDesignChanged, object: nil)

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        let empty = NSTextField(wrappingLabelWithString: "Type #tag in a document, or use Add Tag… (⇧⌘T).")
        empty.font = .systemFont(ofSize: 11)
        empty.textColor = .tertiaryLabelColor
        empty.identifier = .init("empty")

        let root = NSView()
        for v in [header, clearButton, scroll, empty] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(divider)
        NSLayoutConstraint.activate([
            divider.topAnchor.constraint(equalTo: root.topAnchor),
            divider.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            divider.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            header.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 8),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            clearButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            clearButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 2),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            empty.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 6),
            empty.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            empty.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
        ])
        view = root
    }

    /// New tag list; keeps the selection where possible.
    func update(_ newTags: [(name: String, count: Int)]) {
        let selected = selectedTags
        tags = newTags
        updating = true
        table.reloadData()
        let rows = IndexSet(tags.indices.filter { selected.contains(tags[$0].name) })
        table.selectRowIndexes(rows, byExtendingSelection: false)
        updating = false
        view.subviews.first { $0.identifier == .init("empty") }?.isHidden = !tags.isEmpty
        if selectedTags != selected { selectionChanged() }
        clearButton.isHidden = selectedTags.isEmpty
    }

    func select(_ tag: String) {
        guard let row = tags.firstIndex(where: { $0.name == tag }) else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    @objc func clearSelection(_ sender: Any?) {
        table.deselectAll(nil)
    }

    private func selectionChanged() {
        clearButton.isHidden = selectedTags.isEmpty
        delegate?.tagsSelectionChanged(selectedTags)
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { tags.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("TagCell")
        let cell = tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView ?? {
            let c = ThemedCellView()
            c.identifier = id
            c.normalTint = .controlAccentColor
            c.modernTint = Theme.accent
            let image = NSImageView(image: NSImage(systemSymbolName: "number", accessibilityDescription: nil)!)
            let text = NSTextField(labelWithString: "")
            text.lineBreakMode = .byTruncatingTail
            let count = NSTextField(labelWithString: "")
            count.textColor = .tertiaryLabelColor
            count.alignment = .right
            count.identifier = .init("count")
            for v in [image, text, count] as [NSView] {
                v.translatesAutoresizingMaskIntoConstraints = false
                c.addSubview(v)
            }
            c.imageView = image
            c.textField = text
            NSLayoutConstraint.activate([
                image.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 2),
                image.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                image.widthAnchor.constraint(equalToConstant: 14),
                text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 6),
                text.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                count.leadingAnchor.constraint(greaterThanOrEqualTo: text.trailingAnchor, constant: 6),
                count.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -6),
                count.centerYAnchor.constraint(equalTo: c.centerYAnchor),
            ])
            return c
        }()
        cell.textField?.stringValue = tags[row].name
        (cell.subviews.first { $0.identifier == .init("count") } as? NSTextField)?.stringValue = "\(tags[row].count)"
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { ThemedRowView() }

    @objc private func designChanged() { table.applyInterfaceDesign() }

    func tableViewSelectionDidChange(_ notification: Notification) {
        table.applyInterfaceDesign()
        if !updating { selectionChanged() }
    }

    // MARK: Context menu

    private var clickedTag: String? {
        let row = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        return row >= 0 && row < tags.count ? tags[row].name : nil
    }

    @objc private func renameClicked(_ sender: Any?) {
        if let tag = clickedTag { delegate?.tagsRequestRename(tag) }
    }

    @objc private func deleteClicked(_ sender: Any?) {
        if let tag = clickedTag { delegate?.tagsRequestDelete(tag) }
    }
}

private final class TagsTableView: NSTableView {
    var onEscape: (() -> Void)?
    override func becomeFirstResponder() -> Bool { defer { applyInterfaceDesign() }; return super.becomeFirstResponder() }
    override func resignFirstResponder() -> Bool { defer { applyInterfaceDesign() }; return super.resignFirstResponder() }
    override func cancelOperation(_ sender: Any?) { onEscape?() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onEscape?() } else { super.keyDown(with: event) }
    }
}

/// Sidebar: the document tree on top, the tag list below (resizable).
final class SidebarViewController: NSViewController, NSSplitViewDelegate {
    let navigator: NavigatorViewController
    let tagsPanel: TagsViewController

    init(navigator: NavigatorViewController, tags: TagsViewController) {
        self.navigator = navigator
        self.tagsPanel = tags
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let split = NSSplitView()
        split.isVertical = false
        split.dividerStyle = .thin
        split.delegate = self
        addChild(navigator)
        addChild(tagsPanel)
        split.addArrangedSubview(navigator.view)
        split.addArrangedSubview(tagsPanel.view)
        split.setHoldingPriority(.defaultLow, forSubviewAt: 0)
        split.setHoldingPriority(.defaultHigh, forSubviewAt: 1)
        split.autosaveName = "OutlinerSidebarSplit"
        // Paints the Modern design's gradient behind both lists (Classic: transparent).
        let background = ThemedBackgroundView(kind: .sidebar)
        split.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(split)
        NSLayoutConstraint.activate([
            split.topAnchor.constraint(equalTo: background.topAnchor),
            split.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            split.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            split.trailingAnchor.constraint(equalTo: background.trailingAnchor),
        ])
        view = background
        view.frame = NSRect(x: 0, y: 0, width: 240, height: 600)
        DispatchQueue.main.async {
            if UserDefaults.standard.object(forKey: "NSSplitView Subview Frames OutlinerSidebarSplit") == nil {
                split.setPosition(max(200, split.bounds.height - 180), ofDividerAt: 0)
            }
        }
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat {
        max(proposed, 120)
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat {
        min(proposed, splitView.bounds.height - 70)
    }
}
