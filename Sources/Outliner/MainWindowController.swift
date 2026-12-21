import AppKit

final class MainWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation, NSToolbarItemValidation,
                                  NavigatorDelegate, EditorDelegate {
    private let split = NSSplitViewController()
    let navigator = NavigatorViewController()
    let editor = EditorViewController()
    private(set) var store: DocumentStore!
    private var watcher: FileWatcher?
    private var ignoreFileEventsUntil = Date.distantPast

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Outliner"
        window.minSize = NSSize(width: 640, height: 400)
        super.init(window: window)

        let sidebar = NSSplitViewItem(sidebarWithViewController: navigator)
        sidebar.minimumThickness = 180
        sidebar.maximumThickness = 480
        sidebar.canCollapse = true
        let content = NSSplitViewItem(viewController: editor)
        split.addSplitViewItem(sidebar)
        split.addSplitViewItem(content)
        split.splitView.autosaveName = "OutlinerSplit"

        window.contentViewController = split
        window.setContentSize(NSSize(width: 1100, height: 720))
        window.center()
        window.setFrameAutosaveName("OutlinerMainWindow")
        window.delegate = self

        let toolbar = NSToolbar(identifier: "OutlinerToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified

        navigator.delegate = self
        editor.delegate = self

        openRoot(Settings.rootURL)
        NotificationCenter.default.addObserver(self, selector: #selector(rootChanged), name: .rootFolderChanged, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Root folder

    @objc private func rootChanged() { openRoot(Settings.rootURL) }

    private func openRoot(_ url: URL) {
        editor.saveNow()
        editor.detach()
        store = DocumentStore(rootURL: url)
        store.didMutate = { [weak self] in self?.ignoreFileEventsUntil = Date().addingTimeInterval(1.5) }
        navigator.store = store
        editor.store = store
        navigator.reload(expandedPaths: Settings.expandedPaths, select: Settings.lastSelectedPath)
        editor.show(navigator.selectedNode)
        updateTitle()
        watcher = FileWatcher(url: url) { [weak self] events in self?.handleFileEvents(events) }
        window?.makeFirstResponder(navigator.outlineView)
    }

    func saveState() {
        editor.saveNow()
        Settings.expandedPaths = navigator.expandedPaths()
        Settings.lastSelectedPath = navigator.selectedNode?.pathComponents
    }

    // MARK: - External changes

    private func handleFileEvents(_ events: [FileWatcher.Event]) {
        guard Date() >= ignoreFileEventsUntil else { return }
        let relevant = events.filter {
            let name = ($0.path as NSString).lastPathComponent
            return name != ".DS_Store" && name != DocumentStore.orderFileName && !name.hasPrefix(".outliner-tmp")
        }
        guard !relevant.isEmpty else { return }

        // Finder renames arrive as (old path, new path) pairs.
        let renamed = relevant.filter { $0.isRename }
        let fm = FileManager.default
        var i = 0
        while i < renamed.count {
            if i + 1 < renamed.count {
                let a = renamed[i].path, b = renamed[i + 1].path
                if !fm.fileExists(atPath: a), fm.fileExists(atPath: b),
                   (a as NSString).deletingLastPathComponent == (b as NSString).deletingLastPathComponent {
                    store.handleExternalRename(from: a, to: b)
                    i += 2
                    continue
                }
            }
            i += 1
        }
        reloadFromDisk()
    }

    private func reloadFromDisk() {
        let expanded = navigator.expandedPaths()
        let selectedPath = navigator.selectedNode?.pathComponents
        let editorPath = editor.node?.pathComponents
        store.reload()
        navigator.reload(expandedPaths: expanded, select: selectedPath)
        if let editorPath, let node = store.root.node(at: editorPath), node.hasFile || editor.node?.hasFile == false {
            editor.rebind(to: node)
        } else if editorPath != nil {
            editor.detach()
            editor.show(navigator.selectedNode)
        }
        updateTitle()
    }

    // MARK: - Helpers

    private func updateTitle() {
        guard let window else { return }
        if let node = editor.node {
            window.title = node.title
            window.subtitle = node.parent.map { $0.isRoot ? "" : $0.pathComponents.joined(separator: " › ") } ?? ""
        } else {
            window.title = "Outliner"
            window.subtitle = ""
        }
    }

    private func present(_ error: Error) {
        guard let window else { return }
        NSAlert(error: error).beginSheetModal(for: window)
    }

    private func performTreeChange(select node: OutlineNode?, _ change: () throws -> Void) {
        editor.saveNow()
        let expanded = navigator.expandedNodes()
        do { try change() } catch { present(error) }
        navigator.rebuild(expanded: expanded, select: node)
        if let node { editor.reloadIfShowing(node) }
        updateTitle()
    }

    // MARK: - Actions (menu / toolbar)

    @objc func newOutlineDocument(_ sender: Any?) {
        let selected = navigator.selectedNode
        let parent = selected?.parent ?? store.root
        let index = (selected?.indexInParent).map { $0 + 1 } ?? parent.children.count
        createDocument(in: parent, at: index)
    }

    @objc func newChildDocument(_ sender: Any?) {
        let parent = navigator.selectedNode ?? store.root
        createDocument(in: parent, at: parent.children.count)
    }

    private func createDocument(in parent: OutlineNode, at index: Int) {
        var created: OutlineNode?
        performTreeChange(select: nil) {
            created = try store.createDocument(in: parent, at: index)
        }
        guard let created else { return }
        navigator.select(created)
        editor.show(created)
        updateTitle()
        editor.focusTitle()
    }

    @objc func deleteOutlineDocument(_ sender: Any?) {
        guard let node = navigator.selectedNode, let window else { return }
        let alert = NSAlert()
        alert.messageText = "Move “\(node.title)” to the Trash?"
        let n = node.descendantCount
        alert.informativeText = n > 0
            ? "Its \(n) sub-document\(n == 1 ? "" : "s") will be moved to the Trash too."
            : "You can restore it from the Trash."
        alert.addButton(withTitle: "Move to Trash")
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            self.delete(node)
        }
    }

    private func delete(_ node: OutlineNode) {
        guard let parent = node.parent, let index = node.indexInParent else { return }
        if let open = editor.node, open === node || node.isAncestor(of: open) { editor.detach() }
        let expanded = navigator.expandedNodes()
        do { try store.delete(node) } catch { present(error) }
        let next: OutlineNode? = parent.children.isEmpty
            ? (parent.isRoot ? nil : parent)
            : parent.children[min(index, parent.children.count - 1)]
        navigator.rebuild(expanded: expanded, select: next)
        editor.show(next)
        updateTitle()
        window?.makeFirstResponder(navigator.outlineView)
    }

    @objc func renameOutlineDocument(_ sender: Any?) {
        guard let node = navigator.selectedNode else { return }
        navigator.beginRenaming(node)
    }

    @objc func revealInFinder(_ sender: Any?) {
        guard let node = navigator.selectedNode ?? editor.node else {
            NSWorkspace.shared.activateFileViewerSelecting([store.root.childrenFolderURL])
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([node.hasFile ? node.fileURL : node.childrenFolderURL])
    }

    @objc func saveOutlineDocument(_ sender: Any?) { editor.saveNow() }

    @objc func moveDocumentUp(_ sender: Any?) { move(.up) }
    @objc func moveDocumentDown(_ sender: Any?) { move(.down) }
    @objc func moveDocumentLeft(_ sender: Any?) { move(.left) }
    @objc func moveDocumentRight(_ sender: Any?) { move(.right) }

    @objc func focusNavigator(_ sender: Any?) { window?.makeFirstResponder(navigator.outlineView) }
    @objc func focusEditor(_ sender: Any?) { editor.focus() }

    private func move(_ direction: MoveDirection) {
        guard let node = navigator.selectedNode, let parent = node.parent, let index = node.indexInParent else { return }
        let target: (OutlineNode, Int)?
        switch direction {
        case .up:
            target = index > 0 ? (parent, index - 1) : nil
        case .down:
            target = index < parent.children.count - 1 ? (parent, index + 1) : nil
        case .left:
            if let grand = parent.parent, let parentIndex = parent.indexInParent {
                target = (grand, parentIndex + 1)
            } else { target = nil }
        case .right:
            if index > 0 {
                let previous = parent.children[index - 1]
                target = (previous, previous.children.count)
            } else { target = nil }
        }
        guard let (newParent, newIndex) = target else { NSSound.beep(); return }
        performTreeChange(select: node) {
            try store.move(node, to: newParent, at: newIndex)
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool { validate(item.action) }
    func validateToolbarItem(_ item: NSToolbarItem) -> Bool { validate(item.action) }

    private func validate(_ action: Selector?) -> Bool {
        let selected = navigator.selectedNode
        switch action {
        case #selector(deleteOutlineDocument(_:)), #selector(renameOutlineDocument(_:)):
            return selected != nil
        case #selector(moveDocumentUp(_:)):
            return (selected?.indexInParent ?? 0) > 0
        case #selector(moveDocumentDown(_:)):
            guard let s = selected, let i = s.indexInParent else { return false }
            return i < s.parent!.children.count - 1
        case #selector(moveDocumentLeft(_:)):
            return selected?.parent?.isRoot == false
        case #selector(moveDocumentRight(_:)):
            return (selected?.indexInParent ?? 0) > 0
        case #selector(saveOutlineDocument(_:)), #selector(focusEditor(_:)):
            return editor.node != nil
        default:
            return true
        }
    }

    // MARK: - NavigatorDelegate

    func navigator(_ nav: NavigatorViewController, didSelect node: OutlineNode?) {
        editor.show(node)
        updateTitle()
    }

    func navigator(_ nav: NavigatorViewController, move direction: MoveDirection) {
        move(direction)
    }

    func navigator(_ nav: NavigatorViewController, rename node: OutlineNode, to title: String) -> Bool {
        editor.saveNow()
        do {
            try store.rename(node, to: title, uniquify: false)
        } catch {
            present(error)
            return false
        }
        store.syncTitleLine(of: node)
        navigator.refresh(node)
        editor.reloadIfShowing(node)
        updateTitle()
        return true
    }

    func navigatorRequestsEditorFocus(_ nav: NavigatorViewController) { editor.focus() }

    func navigatorRequestsDelete(_ nav: NavigatorViewController) { deleteOutlineDocument(nil) }

    func navigatorExpansionChanged(_ nav: NavigatorViewController) {
        Settings.expandedPaths = navigator.expandedPaths()
    }

    // MARK: - EditorDelegate

    func editor(_ editor: EditorViewController, didRename node: OutlineNode) {
        navigator.refresh(node)
        updateTitle()
    }

    func editor(_ editor: EditorViewController, didSave node: OutlineNode) {
        navigator.refresh(node)
    }

    func editorRequestsNavigatorFocus(_ editor: EditorViewController) {
        editor.saveNow()
        if let node = editor.node { navigator.select(node) }
        window?.makeFirstResponder(navigator.outlineView)
    }

    // MARK: - Window

    func windowWillClose(_ notification: Notification) { saveState() }
    func windowDidResignKey(_ notification: Notification) { editor.saveNow() }

    // MARK: - Toolbar

    private struct ToolItem {
        let id: NSToolbarItem.Identifier, label: String, tip: String, symbol: String, action: Selector
    }

    private static let toolItems: [ToolItem] = [
        ToolItem(id: .init("new"), label: "New Document", tip: "New document below the selection (⌘N)",
                 symbol: "doc.badge.plus", action: #selector(newOutlineDocument(_:))),
        ToolItem(id: .init("newChild"), label: "New Child", tip: "New document inside the selected one (⌘+)",
                 symbol: "plus.rectangle.on.folder", action: #selector(newChildDocument(_:))),
        ToolItem(id: .init("delete"), label: "Delete", tip: "Delete the selected document (⌘-)",
                 symbol: "trash", action: #selector(deleteOutlineDocument(_:))),
        ToolItem(id: .init("up"), label: "Move Up", tip: "Move up (⌘↑ in the navigator)",
                 symbol: "arrow.up", action: #selector(moveDocumentUp(_:))),
        ToolItem(id: .init("down"), label: "Move Down", tip: "Move down (⌘↓ in the navigator)",
                 symbol: "arrow.down", action: #selector(moveDocumentDown(_:))),
        ToolItem(id: .init("outdent"), label: "Out a Level", tip: "Move out a level (⌘← in the navigator)",
                 symbol: "arrow.left", action: #selector(moveDocumentLeft(_:))),
        ToolItem(id: .init("indent"), label: "In a Level", tip: "Move into the document above (⌘→ in the navigator)",
                 symbol: "arrow.right", action: #selector(moveDocumentRight(_:))),
        ToolItem(id: .init("reveal"), label: "Show in Finder", tip: "Show the file in Finder (⇧⌘R)",
                 symbol: "folder", action: #selector(revealInFinder(_:))),
    ]

    private static func ids(_ names: String...) -> [NSToolbarItem.Identifier] { names.map { .init($0) } }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator] + Self.ids("new", "newChild", "delete") + [.space]
            + Self.ids("up", "down", "outdent", "indent") + [.flexibleSpace] + Self.ids("reveal")
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .space, .flexibleSpace] + Self.toolItems.map(\.id)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let spec = Self.toolItems.first(where: { $0.id == id }) else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = spec.label
        item.paletteLabel = spec.label
        item.toolTip = spec.tip
        item.image = NSImage(systemSymbolName: spec.symbol, accessibilityDescription: spec.label)
        item.action = spec.action
        item.target = self
        item.isBordered = true
        return item
    }
}
