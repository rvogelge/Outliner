import AppKit

/// The map on the left, the document on the right. ⌃⌘S (the sidebar command) shows or hides the document.
private final class MapSplitViewController: NSSplitViewController {
    var onToggle: (() -> Void)?
    override func toggleSidebar(_ sender: Any?) { onToggle?() }
}

/// A mind map of a document and everything below it, or of the whole outline.
/// Several can be open; the main window keeps them in step with the tree.
/// The actions have the names of the main window's, so the same menu commands work here.
final class MapWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation,
                                 NSToolbarItemValidation, MapViewDelegate, EditorDelegate {
    let map = MapView()
    let editor = EditorViewController()
    private(set) var root: OutlineNode
    private let model: MapModel
    private weak var outliner: MainWindowController?
    private let scroll = NSScrollView()
    private let split = MapSplitViewController()
    private var editorItem: NSSplitViewItem!

    init(root: OutlineNode, model: MapModel, outliner: MainWindowController) {
        self.root = root
        self.model = model
        self.outliner = outliner
        let window = OutlinerWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 760),
                                    styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.minSize = NSSize(width: 700, height: 420)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        super.init(window: window)

        let background = ThemedBackgroundView(kind: .canvas)
        scroll.documentView = map
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.drawsBackground = false
        scroll.allowsMagnification = true
        scroll.minMagnification = 0.2
        scroll.maxMagnification = 3
        scroll.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: background.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            background.widthAnchor.constraint(greaterThanOrEqualToConstant: 320),
        ])
        let mapController = NSViewController()
        mapController.view = background
        split.addSplitViewItem(NSSplitViewItem(viewController: mapController))
        editorItem = NSSplitViewItem(viewController: editor)
        editorItem.canCollapse = true
        editorItem.isCollapsed = true
        editorItem.holdingPriority = .init(260)
        split.addSplitViewItem(editorItem)
        split.onToggle = { [weak self] in self?.toggleDocument(nil) }

        window.contentViewController = split
        window.setContentSize(NSSize(width: 1200, height: 760))
        window.center()
        window.delegate = self
        window.onControlTab = { [weak self] in self?.switchFocus(nil) }
        let toolbar = NSToolbar(identifier: "OutlinerMapToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified

        map.delegate = self
        map.menu = contextMenu()
        editor.store = model.store
        editor.delegate = self
        editor.isOpenElsewhere = { [weak self] node in
            guard let self, let outliner = self.outliner else { return false }
            return outliner.windowEditing(node, except: self) != nil
        }
        editor.onShowElsewhere = { [weak self] node in
            guard let self else { return }
            self.outliner?.windowEditing(node, except: self)?.showWindow(nil)
        }
        scroll.contentView.postsFrameChangedNotifications = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(viewportChanged), name: NSView.frameDidChangeNotification, object: scroll.contentView)
        center.addObserver(self, selector: #selector(viewportChanged), name: NSScrollView.didEndLiveMagnifyNotification, object: scroll)

        window.layoutIfNeeded()
        map.show(model, root: root)
        map.centerRoot()
        window.makeFirstResponder(map)
        updateTitle()
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func viewportChanged() { map.relayout() }

    // MARK: - Staying in step with the tree

    /// Documents were added, renamed, moved or deleted (anywhere in the app).
    func treeChanged() {
        guard model.contains(root) else { closeDiscarding(); return }
        if let selected = map.selected, selected !== root, !model.contains(selected) || !root.isAncestor(of: selected) {
            map.select(root, scroll: false)
        }
        map.relayout()
        updateTitle()
    }

    struct Paths { let root: [String], selected: [String], editor: [String]? }

    /// What to show again after the tree was re-read from disk (new node objects).
    var paths: Paths {
        Paths(root: root.pathComponents, selected: map.selected?.pathComponents ?? root.pathComponents,
              editor: editor.node?.pathComponents)
    }

    func restore(_ paths: Paths) {
        guard let node = model.root.node(at: paths.root) else { closeDiscarding(); return }
        root = node
        // If the selected node is gone, fall back to its closest remaining ancestor.
        var path = paths.selected
        while path.count > paths.root.count, model.root.node(at: path) == nil { path.removeLast() }
        map.show(model, root: node, selecting: model.root.node(at: path))
        if let old = paths.editor {
            if let node = model.root.node(at: old) { editor.rebind(to: node) } else { editor.detach(); showSelectionInEditor() }
        }
        updateTitle()
    }

    /// The document (or one above it) is deleted: do not write it back.
    func detachEditor(from node: OutlineNode) {
        if let open = editor.node, open === node || node.isAncestor(of: open) { editor.detach() }
    }

    func closeDiscarding() {
        editor.detach()
        window?.close()
    }

    // MARK: - Helpers

    private func updateTitle() {
        window?.title = root.isRoot ? "Mind Map" : "Mind Map – \(root.title)"
        window?.subtitle = node.map { $0.pathComponents.joined(separator: " › ") } ?? ""
    }

    private func present(_ error: Error) {
        guard let window else { return }
        NSAlert(error: error).beginSheetModal(for: window)
    }

    private var isEditorOpen: Bool { !editorItem.isCollapsed }

    /// Shows a document in the panel. A document is edited in one place at a time, so the other
    /// windows save first and then update their note.
    private func edit(_ node: OutlineNode?) {
        guard node !== editor.node else { return }
        let old = editor.node
        outliner?.saveAllEditors()
        editor.show(node)
        outliner?.editingMoved(from: old, to: node, except: self)
    }

    private func showSelectionInEditor() { if isEditorOpen { edit(node) } }

    @discardableResult
    private func change(_ body: () throws -> OutlineNode?) -> Bool {
        map.endEditing(commit: true)
        guard let outliner else { return false }
        do {
            if let result = try outliner.changeTree(body) { map.select(result) }
            return true
        } catch {
            present(error)
            return false
        }
    }

    /// The selected node, if it is a document (not the outline itself).
    private var node: OutlineNode? { map.selected.flatMap { $0.isRoot ? nil : $0 } }
    /// The selected node, if it can be moved in this map (not its root).
    private var branch: OutlineNode? { map.selected.flatMap { $0 === root ? nil : $0 } }

    /// Position for a new node below the selection; at the map's root: a new main branch.
    private var positionBelow: (OutlineNode, Int) {
        guard let branch, let parent = branch.parent, let i = model.mapIndex(of: branch) else { return (root, root.children.count) }
        return (parent, i + 1)
    }

    /// Creates or copies through `body`. New main branches go beside the selected one, or, when the
    /// root is selected, to the emptier of the right and left sides.
    private func add(in parent: OutlineNode, _ body: () throws -> OutlineNode?) -> Bool {
        var side: MapSide?
        let atRoot = parent === root && branch == nil
        if parent === root {
            func count(_ s: MapSide) -> Int { model.children(of: root).filter { model.layout.side(of: $0) == s }.count }
            side = branch.map { model.layout.side(of: $0) } ?? (count(.left) < count(.right) ? .left : .right)
        }
        return change {
            let node = try body()
            if let node, let side {
                // With the root selected, the new branch goes to the end of the chosen side of the ring.
                if atRoot { try model.move(node, to: root, at: model.ringIndex(for: node, side: side, position: nil, mapRoot: root)) }
                model.layout.setSide(side, of: node)
            }
            return node
        }
    }

    // MARK: - Actions

    @objc func newOutlineDocument(_ sender: Any?) {
        map.endEditing(commit: true)
        let (parent, index) = positionBelow
        create(in: parent, at: index)
    }

    @objc func newChildDocument(_ sender: Any?) {
        map.endEditing(commit: true)
        let parent = map.selected ?? root
        create(in: parent, at: parent.children.count)
    }

    private func create(in parent: OutlineNode, at index: Int) {
        if add(in: parent, { try model.create(in: parent, at: index) }) {
            window?.makeFirstResponder(map)
            map.beginRenaming()
        }
    }

    @objc func renameOutlineDocument(_ sender: Any?) { map.beginRenaming() }
    @objc func openNode(_ sender: Any?) { if let node { map(map, open: node) } }

    @objc func openInSeparateWindow(_ sender: Any?) {
        guard let node else { NSSound.beep(); return }
        outliner?.openSeparateWindow(for: node)
    }

    /// The selected node becomes the root of a map of its own.
    @objc func openMindMap(_ sender: Any?) {
        map.endEditing(commit: true)
        outliner?.openMap(root: map.selected ?? root)
    }

    @objc func openFullMindMap(_ sender: Any?) { outliner?.openFullMindMap(sender) }

    @objc func showInOutline(_ sender: Any?) {
        guard let node else { return }
        editor.saveNow()
        outliner?.revealInOutline(node)
    }

    @objc func deleteOutlineDocument(_ sender: Any?) {
        map.endEditing(commit: true)
        guard let branch, let window else { NSSound.beep(); return }
        let path = branch.pathComponents
        let alert = NSAlert()
        alert.messageText = "Move “\(branch.title)” to the Trash?"
        let n = branch.descendantCount
        alert.informativeText = n > 0
            ? "Its \(n) sub-document\(n == 1 ? "" : "s") will be moved to the Trash too."
            : "You can restore it from the Trash."
        alert.addButton(withTitle: "Move to Trash")
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            // Look it up again: the tree may have been re-read meanwhile.
            guard response == .alertFirstButtonReturn, let self, let node = self.model.root.node(at: path) else { return }
            self.delete(node)
        }
    }

    private func delete(_ node: OutlineNode) {
        guard let parent = node.parent else { return }
        let near = model.neighbours(of: node, mapRoot: root)
        let i = near.firstIndex { $0 === node } ?? 0
        let next = i + 1 < near.count ? near[i + 1] : i > 0 ? near[i - 1] : parent
        change {
            outliner?.closeEditors(of: node)
            try model.delete(node)
            return next
        }
        window?.makeFirstResponder(map)
        showSelectionInEditor()
    }

    // The menu's commands follow the navigator; the arrow keys and buttons follow the screen.
    @objc func moveDocumentUp(_ sender: Any?) { move(.up) }
    @objc func moveDocumentDown(_ sender: Any?) { move(.down) }
    @objc func moveDocumentLeft(_ sender: Any?) { move(.left) }
    @objc func moveDocumentRight(_ sender: Any?) { move(.right) }

    private static let arrows: [MoveDirection] = [.up, .down, .left, .right]
    @objc func moveByArrow(_ sender: NSToolbarItem) { map(map, move: Self.arrows[sender.tag]) }
    @objc func placeOnSide(_ sender: NSMenuItem) { map(map, place: MapSide.allCases[sender.tag]) }

    private func side(of node: OutlineNode) -> MapSide { map.item(for: node)?.side ?? .right }

    private func move(_ direction: MoveDirection) {
        map.endEditing(commit: true)
        guard let branch, let target = model.target(for: branch, direction, mapRoot: root) else { NSSound.beep(); return }
        // Coming out next to a main branch: stay on its side.
        move(branch, to: target.parent, at: target.index, side: target.parent === root ? side(of: branch) : nil)
    }

    private func move(_ node: OutlineNode, to parent: OutlineNode, at index: Int, side: MapSide?) {
        change {
            try model.move(node, to: parent, at: index)
            if let side { model.layout.setSide(side, of: node) }
            return node
        }
    }

    @objc func copy(_ sender: Any?) { copyDocument(sender) }
    @objc func paste(_ sender: Any?) { pasteDocument(sender) }

    @objc func copyDocument(_ sender: Any?) {
        guard let node else { NSSound.beep(); return }
        outliner?.saveAllEditors()
        Exporter.copy(node, store: model.store)
    }

    @objc func pasteDocument(_ sender: Any?) {
        let (parent, index) = positionBelow
        paste(into: parent, at: index)
    }

    @objc func pasteAsChildDocument(_ sender: Any?) {
        let parent = map.selected ?? root
        paste(into: parent, at: parent.children.count)
    }

    /// Pastes a copied document, .md files from Finder, or plain text (first line = title).
    private func paste(into parent: OutlineNode, at index: Int) {
        let pb = NSPasteboard.general
        _ = add(in: parent) {
            if let path = pb.string(forType: Exporter.nodePasteboardType) {
                return try model.copy(from: URL(fileURLWithPath: path), to: parent, at: index)
            }
            let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            let docs = urls.filter { $0.pathExtension.lowercased() == "md" }
            if !docs.isEmpty {
                return try docs.enumerated().map { try model.copy(from: $1, to: parent, at: index + $0) }.first
            }
            if let text = pb.string(forType: .string), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return try model.create(fromText: text, in: parent, at: index)
            }
            NSSound.beep()
            return nil
        }
    }

    @objc func duplicateDocument(_ sender: Any?) {
        map.endEditing(commit: true)
        guard let branch else { NSSound.beep(); return }
        let (parent, index) = positionBelow
        _ = add(in: parent) { try model.copy(from: branch.fileURL, to: parent, at: index) }
    }

    @objc func revealInFinder(_ sender: Any?) {
        let url = node.map { $0.hasFile ? $0.fileURL : $0.childrenFolderURL } ?? model.root.childrenFolderURL
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @objc func saveOutlineDocument(_ sender: Any?) { outliner?.saveAllEditors() }

    @objc func toggleDocument(_ sender: Any?) {
        if isEditorOpen {
            window?.makeFirstResponder(map)
            edit(nil)
            editorItem.isCollapsed = true
        } else {
            editorItem.isCollapsed = false
            showSelectionInEditor()
        }
    }

    @objc func switchFocus(_ sender: Any?) {
        if window?.firstResponder === editor.textView { editorRequestsNavigatorFocus(editor) } else { openNode(nil) }
    }

    // MARK: Zoom

    @objc func zoomMapIn(_ sender: Any?) { zoom(to: scroll.magnification * 1.25) }
    @objc func zoomMapOut(_ sender: Any?) { zoom(to: scroll.magnification / 1.25) }
    @objc func actualMapSize(_ sender: Any?) { zoom(to: 1) }

    @objc func fitMap(_ sender: Any?) {
        let used = map.items.reduce(NSRect.null) { $0.union($1.frame) }.insetBy(dx: -40, dy: -40)
        guard !used.isNull else { return }
        // Fit around the root, so it stays in the centre.
        let c = NSPoint(x: map.bounds.midX, y: map.bounds.midY)
        let w = max(c.x - used.minX, used.maxX - c.x), h = max(c.y - used.minY, used.maxY - c.y)
        let size = scroll.contentView.frame.size
        scroll.magnification = min(1, size.width / (2 * w), size.height / (2 * h))
        map.relayout()
        map.centerRoot()
    }

    private func zoom(to value: CGFloat) {
        scroll.magnification = value
        map.relayout()
        map.scrollToSelection()
    }

    // MARK: - Validation

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(placeOnSide(_:)) {
            let main = branch.flatMap { $0.parent === root ? $0 : nil }
            item.state = main.map { side(of: $0) == MapSide.allCases[item.tag] } == true ? .on : .off
            return main != nil
        }
        return validate(item.action)
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        if item.action == #selector(moveByArrow(_:)) { return branch != nil }
        return validate(item.action)
    }

    private func validate(_ action: Selector?) -> Bool {
        func canMove(_ d: MoveDirection) -> Bool { branch.map { model.target(for: $0, d, mapRoot: root) != nil } ?? false }
        switch action {
        case #selector(moveDocumentUp(_:))?: return canMove(.up)
        case #selector(moveDocumentDown(_:))?: return canMove(.down)
        case #selector(moveDocumentLeft(_:))?: return canMove(.left)
        case #selector(moveDocumentRight(_:))?: return canMove(.right)
        case #selector(deleteOutlineDocument(_:))?, #selector(duplicateDocument(_:))?, #selector(openMindMap(_:))?: return branch != nil
        case #selector(renameOutlineDocument(_:))?, #selector(openNode(_:))?, #selector(copy(_:))?, #selector(copyDocument(_:))?,
             #selector(openInSeparateWindow(_:))?, #selector(showInOutline(_:))?: return node != nil
        default: return true
        }
    }

    // MARK: - MapViewDelegate

    func mapSelectionChanged(_ map: MapView) {
        showSelectionInEditor()
        updateTitle()
    }

    func map(_ map: MapView, open node: OutlineNode) {
        guard !node.isRoot else { return }
        map.select(node, scroll: false)
        editorItem.isCollapsed = false
        edit(node)
        editor.focus()
        // The map got narrower.
        DispatchQueue.main.async { map.scrollToSelection() }
    }

    func map(_ map: MapView, move arrow: MoveDirection) {
        map.endEditing(commit: true)
        guard let branch else { NSSound.beep(); return }
        let side = side(of: branch)
        var direction = side.meaning(of: arrow)
        // Main branches run clockwise: on the left (bottom → top) and at the bottom (right → left)
        // the previous sibling lies the other way on screen.
        if branch.parent === root, side.isRingReversed {
            if direction == .up { direction = .down } else if direction == .down { direction = .up }
        }
        // A main branch cannot leave the map: towards the root means to the other side of it.
        if direction == .left, branch.parent === root { place(branch, side.opposite) } else { move(direction) }
    }

    func map(_ map: MapView, place side: MapSide) {
        map.endEditing(commit: true)
        guard let branch, branch.parent === root else { NSSound.beep(); return }
        place(branch, side)
    }

    /// Puts a main branch at the end of `side` (clockwise), moving it in the navigator's order to match.
    private func place(_ branch: OutlineNode, _ side: MapSide) {
        change {
            let index = model.ringIndex(for: branch, side: side, position: nil, mapRoot: root)
            try model.move(branch, to: root, at: index)
            model.layout.setSide(side, of: branch)
            return branch
        }
    }

    func map(_ map: MapView, move node: OutlineNode, to parent: OutlineNode, at index: Int, side: MapSide?) {
        move(node, to: parent, at: index, side: side)
    }

    func map(_ map: MapView, rename node: OutlineNode, to title: String) -> Bool {
        do { _ = try outliner?.changeTree { try model.rename(node, to: title); return node } } catch { present(error); return false }
        return true
    }

    func mapRequestsChild(_ map: MapView) { newChildDocument(nil) }
    func mapRequestsDelete(_ map: MapView) { deleteOutlineDocument(nil) }

    func mapLayoutChanged(_ map: MapView) { outliner?.mapLayoutChanged(by: self) }

    // MARK: - EditorDelegate

    func editor(_ editor: EditorViewController, didRename node: OutlineNode) { outliner?.editorDidRename(node) }
    func editor(_ editor: EditorViewController, didSave node: OutlineNode) { outliner?.editorDidSave(node) }

    func editorRequestsNavigatorFocus(_ editor: EditorViewController) {
        editor.saveNow()
        window?.makeFirstResponder(map)
    }

    // MARK: - Window

    func windowDidResignKey(_ notification: Notification) { editor.saveNow() }

    func windowWillClose(_ notification: Notification) {
        if model.contains(root) { map.endEditing(commit: true) }
        edit(nil)
        outliner?.mapWindowWillClose(self)
    }

    // MARK: - Toolbar and context menu

    private static let toolbarItems: [(id: String, title: String, symbol: String, action: Selector)] = [
        ("new", "New Node (⌘N)", "plus", #selector(newOutlineDocument(_:))),
        ("child", "New Child Node (⇥)", "plus.square.on.square", #selector(newChildDocument(_:))),
        ("delete", "Delete Node (⌘-)", "trash", #selector(deleteOutlineDocument(_:))),
        ("up", "Move Up (⌘↑)", "arrow.up", #selector(moveByArrow(_:))),
        ("down", "Move Down (⌘↓)", "arrow.down", #selector(moveByArrow(_:))),
        ("left", "Move Left (⌘←)", "arrow.left", #selector(moveByArrow(_:))),
        ("right", "Move Right (⌘→)", "arrow.right", #selector(moveByArrow(_:))),
        ("map", "Open as Mind Map (⌃⌘M)", "point.3.connected.trianglepath.dotted", #selector(openMindMap(_:))),
        ("fit", "Fit Map in Window (⌥⌘9)", "arrow.up.left.and.arrow.down.right", #selector(fitMap(_:))),
        ("document", "Show / Hide Document (⌃⌘S)", "sidebar.right", #selector(toggleDocument(_:))),
    ]

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        ["new", "child", "delete"].map { .init($0) } + [.space] + ["up", "down", "left", "right"].map { .init($0) }
            + [.flexibleSpace] + ["map", "fit", "document"].map { .init($0) }
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let spec = Self.toolbarItems.first(where: { $0.id == id.rawValue }) else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = spec.title
        item.toolTip = spec.title
        item.image = NSImage(systemSymbolName: spec.symbol, accessibilityDescription: spec.title)
        item.isBordered = true
        item.target = self
        item.action = spec.action
        item.tag = ["up", "down", "left", "right"].firstIndex(of: spec.id) ?? 0
        return item
    }

    private func contextMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) { menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self }
        add("Open", #selector(openNode(_:)))
        add("Open as Mind Map", #selector(openMindMap(_:)))
        add("Open in Separate Window", #selector(openInSeparateWindow(_:)))
        add("Show in Outline", #selector(showInOutline(_:)))
        menu.addItem(.separator())
        let sides = NSMenu()
        for (i, title) in ["Right   (⌥⌘→)", "Left   (⌥⌘←)", "Top   (⌥⌘↑)", "Bottom   (⌥⌘↓)"].enumerated() {
            let item = sides.addItem(withTitle: title, action: #selector(placeOnSide(_:)), keyEquivalent: "")
            item.tag = i   // MapSide.allCases
            item.target = self
        }
        menu.addItem(withTitle: "Side of the Root", action: nil, keyEquivalent: "").submenu = sides
        menu.addItem(.separator())
        add("New Node", #selector(newOutlineDocument(_:)))
        add("New Child Node", #selector(newChildDocument(_:)))
        add("Rename", #selector(renameOutlineDocument(_:)))
        menu.addItem(.separator())
        add("Copy", #selector(copyDocument(_:)))
        add("Paste", #selector(pasteDocument(_:)))
        add("Paste as Child", #selector(pasteAsChildDocument(_:)))
        add("Duplicate", #selector(duplicateDocument(_:)))
        menu.addItem(.separator())
        add("Reveal in Finder", #selector(revealInFinder(_:)))
        add("Delete…", #selector(deleteOutlineDocument(_:)))
        return menu
    }
}
