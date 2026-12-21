import AppKit

enum MoveDirection { case up, down, left, right }

protocol NavigatorDelegate: AnyObject {
    func navigator(_ nav: NavigatorViewController, didSelect node: OutlineNode?)
    func navigator(_ nav: NavigatorViewController, move direction: MoveDirection)
    func navigator(_ nav: NavigatorViewController, rename node: OutlineNode, to title: String) -> Bool
    func navigatorRequestsEditorFocus(_ nav: NavigatorViewController)
    func navigatorRequestsDelete(_ nav: NavigatorViewController)
    func navigatorExpansionChanged(_ nav: NavigatorViewController)
}

/// Outline view that turns ⌘+arrow keys into move commands.
final class NavigatorOutlineView: NSOutlineView {
    var onKey: ((NSEvent) -> Bool)?

    override func keyDown(with event: NSEvent) {
        if onKey?(event) == true { return }
        super.keyDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if row >= 0, !selectedRowIndexes.contains(row) {
            selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        return super.menu(for: event)
    }
}

final class NavigatorViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTextFieldDelegate {
    weak var delegate: NavigatorDelegate?
    var store: DocumentStore?
    let outlineView = NavigatorOutlineView()
    private var suppressSelection = false

    override func loadView() {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("title"))
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.style = .sourceList
        outlineView.rowSizeStyle = .default
        outlineView.floatsGroupRows = false
        outlineView.autoresizesOutlineColumn = true
        outlineView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.onKey = { [weak self] in self?.handleKey($0) ?? false }

        let menu = NSMenu()
        menu.addItem(withTitle: "New Document", action: #selector(MainWindowController.newOutlineDocument(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "New Child Document", action: #selector(MainWindowController.newChildDocument(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Rename", action: #selector(MainWindowController.renameOutlineDocument(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Reveal in Finder", action: #selector(MainWindowController.revealInFinder(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Delete…", action: #selector(MainWindowController.deleteOutlineDocument(_:)), keyEquivalent: "")
        outlineView.menu = menu

        scroll.documentView = outlineView
        view = scroll
    }

    // MARK: - Keyboard

    private func handleKey(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if mods == .command {
            switch event.specialKey {
            case .upArrow?: delegate?.navigator(self, move: .up); return true
            case .downArrow?: delegate?.navigator(self, move: .down); return true
            case .leftArrow?: delegate?.navigator(self, move: .left); return true
            case .rightArrow?: delegate?.navigator(self, move: .right); return true
            default: break
            }
            if event.keyCode == 51 { delegate?.navigatorRequestsDelete(self); return true } // ⌘⌫
        }
        if mods.isEmpty, event.keyCode == 36 || event.keyCode == 76 { // Return / Enter
            delegate?.navigatorRequestsEditorFocus(self)
            return true
        }
        return false
    }

    // MARK: - Selection & reload

    var selectedNode: OutlineNode? {
        outlineView.selectedRow >= 0 ? outlineView.item(atRow: outlineView.selectedRow) as? OutlineNode : nil
    }

    func select(_ node: OutlineNode?, notify: Bool = false) {
        suppressSelection = !notify
        defer { suppressSelection = false }
        guard let node else { outlineView.deselectAll(nil); return }
        var ancestors: [OutlineNode] = []
        var p = node.parent
        while let cur = p, !cur.isRoot { ancestors.insert(cur, at: 0); p = cur.parent }
        ancestors.forEach { outlineView.expandItem($0) }
        let row = outlineView.row(forItem: node)
        if row >= 0 {
            outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            outlineView.scrollRowToVisible(row)
        }
    }

    /// Nodes currently expanded (object identity; use before changing the tree).
    func expandedNodes() -> [OutlineNode] {
        guard let root = store?.root else { return [] }
        var result: [OutlineNode] = []
        func walk(_ n: OutlineNode) {
            for c in n.children where outlineView.isItemExpanded(c) {
                result.append(c)
                walk(c)
            }
        }
        walk(root)
        return result
    }

    func expandedPaths() -> Set<String> { Set(expandedNodes().map(\.pathKey)) }

    /// Reload after an in-app change; the node objects are the same.
    func rebuild(expanded: [OutlineNode], select node: OutlineNode?) {
        let ids = Set(expanded.map(ObjectIdentifier.init))
        reload { ids.contains(ObjectIdentifier($0)) }
        select(node)
    }

    /// Reload after the tree was re-read from disk (new node objects).
    func reload(expandedPaths: Set<String>, select path: [String]?) {
        reload { expandedPaths.contains($0.pathKey) }
        select(path.flatMap { store?.root.node(at: $0) })
    }

    private func reload(isExpanded: (OutlineNode) -> Bool) {
        suppressSelection = true
        defer { suppressSelection = false }
        outlineView.reloadData()
        guard let root = store?.root else { return }
        func walk(_ n: OutlineNode) {
            for c in n.children where isExpanded(c) && !c.children.isEmpty {
                outlineView.expandItem(c)
                walk(c)
            }
        }
        walk(root)
    }

    func refresh(_ node: OutlineNode) {
        outlineView.reloadItem(node, reloadChildren: false)
    }

    func beginRenaming(_ node: OutlineNode) {
        let row = outlineView.row(forItem: node)
        guard row >= 0 else { return }
        outlineView.editColumn(0, row: row, with: nil, select: true)
    }

    // MARK: - Data source

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let store else { return 0 }
        return ((item as? OutlineNode) ?? store.root).children.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        ((item as? OutlineNode) ?? store!.root).children[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        !((item as? OutlineNode)?.children.isEmpty ?? true)
    }

    // MARK: - Delegate

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? OutlineNode else { return nil }
        let id = NSUserInterfaceItemIdentifier("NodeCell")
        let cell = outlineView.makeView(withIdentifier: id, owner: self) as? NSTableCellView ?? makeCell(id)
        cell.textField?.stringValue = node.title
        let symbol: String
        if !node.hasFile { symbol = "folder" }
        else if node.children.isEmpty { symbol = "doc.text" }
        else { symbol = "doc.on.doc" }
        cell.imageView?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        return cell
    }

    private func makeCell(_ id: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = id
        let image = NSImageView()
        image.translatesAutoresizingMaskIntoConstraints = false
        image.contentTintColor = .secondaryLabelColor
        let text = NSTextField(labelWithString: "")
        text.translatesAutoresizingMaskIntoConstraints = false
        text.lineBreakMode = .byTruncatingTail
        text.isEditable = true
        text.delegate = self
        cell.addSubview(image)
        cell.addSubview(text)
        cell.imageView = image
        cell.textField = text
        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: 16),
            text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 6),
            text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
            text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !suppressSelection else { return }
        delegate?.navigator(self, didSelect: selectedNode)
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        if !suppressSelection { delegate?.navigatorExpansionChanged(self) }
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        if !suppressSelection { delegate?.navigatorExpansionChanged(self) }
    }

    // MARK: - Inline rename

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        let row = outlineView.row(for: field)
        guard row >= 0, let node = outlineView.item(atRow: row) as? OutlineNode else { return }
        let newTitle = field.stringValue
        if newTitle == node.title { return }
        if delegate?.navigator(self, rename: node, to: newTitle) != true {
            field.stringValue = node.title
        }
        view.window?.makeFirstResponder(outlineView)
    }
}
