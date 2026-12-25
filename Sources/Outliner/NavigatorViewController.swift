import AppKit

enum MoveDirection { case up, down, left, right }

protocol NavigatorDelegate: AnyObject {
    func navigator(_ nav: NavigatorViewController, importFiles urls: [URL], into parent: OutlineNode?, at index: Int)
    func navigatorSearchChanged(_ nav: NavigatorViewController)
    func navigator(_ nav: NavigatorViewController, didSelect node: OutlineNode?)
    func navigator(_ nav: NavigatorViewController, move direction: MoveDirection)
    func navigator(_ nav: NavigatorViewController, rename node: OutlineNode, to title: String) -> Bool
    func navigatorRequestsEditorFocus(_ nav: NavigatorViewController)
    func navigatorRequestsDelete(_ nav: NavigatorViewController)
    func navigatorExpansionChanged(_ nav: NavigatorViewController)
    func navigator(_ nav: NavigatorViewController, moveNode node: OutlineNode, to parent: OutlineNode, at index: Int)
    func navigator(_ nav: NavigatorViewController, openMindMapWithRoot node: OutlineNode)
}

/// Outline view that turns ⌘+arrow keys into move commands.
final class NavigatorOutlineView: NSOutlineView {
    var onKey: ((NSEvent) -> Bool)?

    override func becomeFirstResponder() -> Bool { defer { applyInterfaceDesign() }; return super.becomeFirstResponder() }
    override func resignFirstResponder() -> Bool { defer { applyInterfaceDesign() }; return super.resignFirstResponder() }

    override func keyDown(with event: NSEvent) {
        if onKey?(event) == true { return }
        super.keyDown(with: event)
    }

    var rootMenu: NSMenu?

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if row >= 0, (item(atRow: row) as? OutlineNode)?.isRoot == true { return rootMenu }
        if row >= 0, !selectedRowIndexes.contains(row) {
            selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        return super.menu(for: event)
    }
}

final class NavigatorViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTextFieldDelegate,
                                     NSSearchFieldDelegate {
    weak var delegate: NavigatorDelegate?
    var store: DocumentStore?
    let outlineView = NavigatorOutlineView()
    private var suppressSelection = false

    // MARK: - Tag filter

    /// Selected tags; documents must carry all of them. Empty = whole tree.
    private(set) var filterTags: Set<String> = []
    private var visible: Set<ObjectIdentifier> = []
    private var matching: Set<ObjectIdentifier> = []
    private var expandedBeforeFilter: Set<String> = []
    /// Words typed in the search field (folded). Documents must contain all of them.
    private(set) var searchTerms: [String] = []
    let searchField = NSSearchField()
    var isFiltering: Bool { !filterTags.isEmpty || !searchTerms.isEmpty }

    func setFilter(_ tags: Set<String>) {
        applyFilter(tags: tags, terms: searchTerms)
    }

    func setSearch(_ query: String) {
        let terms = DocumentStore.fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
        applyFilter(tags: filterTags, terms: terms)
    }

    private func applyFilter(tags: Set<String>, terms: [String]) {
        guard tags != filterTags || terms != searchTerms else { return }
        let selectedPath = selectedNode?.pathComponents
        if !isFiltering { expandedBeforeFilter = expandedPaths() }
        filterTags = tags
        searchTerms = terms
        if !isFiltering {
            reload(expandedPaths: expandedBeforeFilter, select: selectedPath)
        } else {
            refilter(select: selectedPath)
        }
    }

    /// Recomputes which documents are shown (after tags or the tree changed).
    func refilter(select path: [String]? = nil) {
        guard isFiltering, let root = store?.root else { return }
        let keepPath = path ?? selectedNode?.pathComponents
        matching = []
        visible = []
        func matchesSearch(_ node: OutlineNode) -> Bool {
            let title = DocumentStore.fold(node.title)
            return searchTerms.allSatisfy { title.contains($0) || node.searchText.contains($0) }
        }
        for node in root.subtree where !node.isRoot && filterTags.allSatisfy({ Tags.matches(node.tags, $0) })
            && matchesSearch(node) {
            matching.insert(ObjectIdentifier(node))
            var n: OutlineNode? = node
            while let cur = n, !cur.isRoot {
                visible.insert(ObjectIdentifier(cur))
                n = cur.parent
            }
        }
        suppressSelection = true
        outlineView.reloadData()
        outlineView.expandItem(nil, expandChildren: true)
        suppressSelection = false
        if let keepPath, let node = root.node(at: keepPath), visible.contains(ObjectIdentifier(node)) {
            select(node)
        }
    }

    func isMatching(_ node: OutlineNode) -> Bool { !isFiltering || matching.contains(ObjectIdentifier(node)) }

    private func children(of node: OutlineNode) -> [OutlineNode] {
        isFiltering ? node.children.filter { visible.contains(ObjectIdentifier($0)) } : node.children
    }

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
        outlineView.registerForDraggedTypes([Self.dragType, .fileURL])
        outlineView.setDraggingSourceOperationMask(.move, forLocal: true)
        outlineView.setDraggingSourceOperationMask(.copy, forLocal: false)
        // A click only selects; a double click renames.
        outlineView.target = self
        outlineView.doubleAction = #selector(doubleClicked(_:))

        let menu = NSMenu()
        menu.addItem(withTitle: "New Document", action: #selector(MainWindowController.newOutlineDocument(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "New Child Document", action: #selector(MainWindowController.newChildDocument(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Open in Separate Window", action: #selector(MainWindowController.openInSeparateWindow(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Open as Mind Map", action: #selector(MainWindowController.openMindMap(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Copy", action: #selector(MainWindowController.copyDocument(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Paste", action: #selector(MainWindowController.pasteDocument(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Paste as Child", action: #selector(MainWindowController.pasteAsChildDocument(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Duplicate", action: #selector(MainWindowController.duplicateDocument(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Send by Mail…", action: #selector(MainWindowController.mailDocument(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Rename", action: #selector(MainWindowController.renameOutlineDocument(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Reveal in Finder", action: #selector(MainWindowController.revealInFinder(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Delete…", action: #selector(MainWindowController.deleteOutlineDocument(_:)), keyEquivalent: "")
        outlineView.menu = menu
        let rootMenu = NSMenu()
        rootMenu.addItem(withTitle: "New Document", action: #selector(MainWindowController.newTopLevelDocument(_:)), keyEquivalent: "")
        rootMenu.addItem(.separator())
        rootMenu.addItem(withTitle: "Reveal in Finder", action: #selector(MainWindowController.revealRootInFinder(_:)), keyEquivalent: "")
        rootMenu.addItem(withTitle: "Change Folder…", action: #selector(AppDelegate.showSettings(_:)), keyEquivalent: "")
        outlineView.rootMenu = rootMenu
        outlineView.applyInterfaceDesign()
        NotificationCenter.default.addObserver(self, selector: #selector(designChanged), name: .interfaceDesignChanged, object: nil)

        scroll.documentView = outlineView

        searchField.placeholderString = "Search"
        searchField.sendsSearchStringImmediately = true
        searchField.sendsWholeSearchString = false
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(searchChanged(_:))
        searchField.controlSize = .regular
        if let cell = searchField.cell as? NSSearchFieldCell { cell.cancelButtonCell?.action = #selector(clearSearch(_:)); cell.cancelButtonCell?.target = self }

        let root = NSView()
        for v in [searchField, scroll] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: 6),
            searchField.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            searchField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        view = root
    }

    // MARK: - Search field

    @objc private func searchChanged(_ sender: NSSearchField) {
        setSearch(sender.stringValue)
        delegate?.navigatorSearchChanged(self)
    }

    @objc func clearSearch(_ sender: Any?) {
        searchField.stringValue = ""
        searchChanged(searchField)
    }

    func focusSearch() {
        view.window?.makeFirstResponder(searchField)
        searchField.currentEditor()?.selectAll(nil)
    }

    /// ↓ / Return go to the results, Esc clears the search (then goes to the tree).
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if control !== searchField {
            // Esc while renaming: keep the old name.
            guard selector == #selector(NSResponder.cancelOperation(_:)), let field = control as? NSTextField else { return false }
            let row = outlineView.row(for: field)
            if row >= 0, let node = outlineView.item(atRow: row) as? OutlineNode { field.stringValue = node.title }
            field.abortEditing()
            field.isEditable = false
            view.window?.makeFirstResponder(outlineView)
            return true
        }
        switch selector {
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertNewline(_:)):
            view.window?.makeFirstResponder(outlineView)
            if selectedNode == nil || outlineView.selectedRow < 0, let first = firstMatch() {
                select(first, notify: true)
            }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            if searchField.stringValue.isEmpty {
                view.window?.makeFirstResponder(outlineView)
            } else {
                clearSearch(nil)
            }
            return true
        default:
            return false
        }
    }

    private func firstMatch() -> OutlineNode? {
        guard let root = store?.root else { return nil }
        return root.subtree.first { !$0.isRoot && matching.contains(ObjectIdentifier($0)) }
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
        if let root = store?.root { outlineView.expandItem(root) }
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

    /// Expansion to remember (the unfiltered tree's, while a tag filter is on).
    var persistentExpandedPaths: Set<String> { isFiltering ? expandedBeforeFilter : expandedPaths() }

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
        if isFiltering { refilter(); return }
        suppressSelection = true
        defer { suppressSelection = false }
        outlineView.reloadData()
        guard let root = store?.root else { return }
        outlineView.expandItem(root)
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
        guard row >= 0,
              let field = (outlineView.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView)?.textField
        else { return }
        // Titles are editable only while renaming, so a single click never starts editing.
        field.isEditable = true
        outlineView.editColumn(0, row: row, with: nil, select: true)
    }

    @objc private func doubleClicked(_ sender: Any?) {
        let row = outlineView.clickedRow
        if row >= 0, (outlineView.item(atRow: row) as? OutlineNode)?.isRoot == true { return }
        // ⇧ double click anywhere on the row: a mind map with this document as its root.
        if row >= 0, let node = outlineView.item(atRow: row) as? OutlineNode,
           NSApp.currentEvent?.modifierFlags.intersection([.shift, .command, .option, .control]) == .shift {
            delegate?.navigator(self, openMindMapWithRoot: node)
            return
        }
        guard row >= 0, let node = outlineView.item(atRow: row) as? OutlineNode,
              let field = (outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) as? NSTableCellView)?.textField,
              let event = NSApp.currentEvent else { return }
        // Only on the title (not on the disclosure triangle or the icon).
        let point = field.convert(event.locationInWindow, from: nil)
        guard field.bounds.insetBy(dx: 0, dy: -4).contains(point) else { return }
        beginRenaming(node)
    }

    // MARK: - Data source

    // The root folder is the one top-level row; the documents hang below it.

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let store else { return 0 }
        guard let node = item as? OutlineNode else { return 1 }
        return children(of: node).count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? OutlineNode else { return store!.root }
        return children(of: node)[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? OutlineNode else { return false }
        return !children(of: node).isEmpty
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        (item as? OutlineNode)?.isRoot != true
    }

    func outlineView(_ outlineView: NSOutlineView, shouldCollapseItem item: Any) -> Bool {
        (item as? OutlineNode)?.isRoot != true
    }

    // MARK: - Drag documents (move inside the tree; to Finder, Mail… as the .md file)

    private static let dragType = NSPasteboard.PasteboardType("local.outliner.dragged-document")
    private var draggedNode: OutlineNode?

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let node = item as? OutlineNode, !node.isRoot, outlineView.editedRow < 0 else { return nil }
        let pbItem = NSPasteboardItem()
        pbItem.setString(node.pathKey, forType: Self.dragType)
        if node.hasFile { pbItem.setString(node.fileURL.absoluteString, forType: .fileURL) }
        return pbItem
    }

    func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession,
                     willBeginAt screenPoint: NSPoint, forItems draggedItems: [Any]) {
        draggedNode = draggedItems.first as? OutlineNode
    }

    func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession,
                     endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        draggedNode = nil
    }

    /// The document being dragged inside this tree, if any.
    private func internalDrag(_ info: NSDraggingInfo) -> OutlineNode? {
        guard (info.draggingSource as? NSOutlineView) === outlineView,
              info.draggingPasteboard.string(forType: Self.dragType) != nil else { return nil }
        return draggedNode
    }

    // MARK: - Drop .md files / folders from Finder

    private func droppedMarkdown(_ info: NSDraggingInfo) -> [URL] {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                       options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { url in
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
            return isDir.boolValue || ["md", "markdown"].contains(url.pathExtension.lowercased())
        }
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo,
                     proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        guard !isFiltering, let store else { return [] }
        if item == nil {
            outlineView.setDropItem(store.root, dropChildIndex: index <= 0 ? 0 : store.root.children.count)
        }
        if let node = internalDrag(info) {
            let target = item as? OutlineNode
            // Not onto or into itself.
            if let target, target === node || node.isAncestor(of: target) { return [] }
            return .move
        }
        guard !droppedMarkdown(info).isEmpty else { return [] }
        return .copy
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo,
                     item: Any?, childIndex index: Int) -> Bool {
        if let node = internalDrag(info), let store {
            let parent = (item as? OutlineNode) ?? store.root
            var target = index < 0 ? parent.children.count : index   // dropped onto a document: last child
            // The index counts the dragged document itself when it stays in the same parent.
            if parent === node.parent, let old = node.indexInParent, old < target { target -= 1 }
            if parent === node.parent, target == node.indexInParent { return false }
            delegate?.navigator(self, moveNode: node, to: parent, at: target)
            return true
        }
        let urls = droppedMarkdown(info)
        guard !urls.isEmpty else { return false }
        delegate?.navigator(self, importFiles: urls, into: item as? OutlineNode ?? store?.root, at: index)
        return true
    }

    // MARK: - Delegate

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? OutlineNode else { return nil }
        let id = NSUserInterfaceItemIdentifier("NodeCell")
        let cell = outlineView.makeView(withIdentifier: id, owner: self) as? NSTableCellView ?? makeCell(id)
        cell.textField?.stringValue = node.title
        cell.textField?.textColor = node.isRoot || isMatching(node) ? .labelColor : .tertiaryLabelColor
        cell.toolTip = node.isRoot ? node.childrenFolderURL.path : nil
        let symbol: String
        if node.isRoot { symbol = "folder.fill" }
        else if !node.hasFile { symbol = "folder" }
        else if node.children.isEmpty { symbol = "doc.text" }
        else { symbol = "doc.on.doc" }
        cell.imageView?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        return cell
    }

    private func makeCell(_ id: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let cell = ThemedCellView()
        cell.identifier = id
        cell.normalTint = .secondaryLabelColor
        cell.modernTint = Theme.inkSecondary
        let image = NSImageView()
        image.translatesAutoresizingMaskIntoConstraints = false
        let text = NSTextField(labelWithString: "")
        text.translatesAutoresizingMaskIntoConstraints = false
        text.lineBreakMode = .byTruncatingTail
        text.isEditable = false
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

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? { ThemedRowView() }

    @objc private func designChanged() { outlineView.applyInterfaceDesign() }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        outlineView.applyInterfaceDesign()
        guard !suppressSelection else { return }
        delegate?.navigator(self, didSelect: selectedNode)
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        if !suppressSelection && !isFiltering { delegate?.navigatorExpansionChanged(self) }
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        if !suppressSelection && !isFiltering { delegate?.navigatorExpansionChanged(self) }
    }

    // MARK: - Inline rename

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        field.isEditable = false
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
