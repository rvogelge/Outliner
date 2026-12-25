import AppKit
import UniformTypeIdentifiers

final class MainWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSMenuDelegate, NSMenuItemValidation, NSToolbarItemValidation,
                                  NavigatorDelegate, EditorDelegate, TagsDelegate {
    private let split = NSSplitViewController()
    let navigator = NavigatorViewController()
    let editor = EditorViewController()
    let tagsPanel = TagsViewController()
    private lazy var sidebarController = SidebarViewController(navigator: navigator, tags: tagsPanel)
    private(set) var store: DocumentStore!
    private var watcher: FileWatcher?
    private var ignoreFileEventsUntil = Date.distantPast

    init() {
        let window = OutlinerWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Outliner"
        window.minSize = NSSize(width: 640, height: 400)
        super.init(window: window)

        let sidebar = NSSplitViewItem(sidebarWithViewController: sidebarController)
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
        // No separate title-bar band over the document: it started 2 pt left of the sidebar
        // divider and left a visible step. The sidebar now runs to the top edge.
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none

        navigator.delegate = self
        editor.delegate = self
        editor.isOpenElsewhere = { [weak self] node in self?.windowEditing(node) != nil }
        editor.onShowElsewhere = { [weak self] node in self?.windowEditing(node)?.showWindow(nil) }
        tagsPanel.delegate = self
        window.onControlTab = { [weak self] in self?.switchFocus(nil) }

        openRoot(Settings.rootURL)
        NotificationCenter.default.addObserver(self, selector: #selector(rootChanged), name: .rootFolderChanged, object: nil)
        DispatchQueue.main.async { [weak self] in self?.restoreDocumentWindows() }
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Root folder

    @objc private func rootChanged() { openRoot(Settings.rootURL) }

    private func openRoot(_ url: URL) {
        saveAllEditors()
        for wc in documentWindows { wc.window?.close() }
        for wc in mapWindows { wc.window?.close() }
        editor.detach()
        store = DocumentStore(rootURL: url)
        store.didMutate = { [weak self] in self?.ignoreFileEventsUntil = Date().addingTimeInterval(1.5) }
        navigator.store = store
        editor.store = store
        installManualIfNeeded()
        mapModel = MapModel(store: store, layout: MapLayout(rootURL: url))
        tagsPanel.clearSelection(nil)
        navigator.setFilter([])
        navigator.reload(expandedPaths: Settings.expandedPaths, select: Settings.lastSelectedPath)
        refreshTags()
        editor.show(navigator.selectedNode)
        updateTitle()
        watcher = FileWatcher(url: url) { [weak self] events in self?.handleFileEvents(events) }
        window?.makeFirstResponder(navigator.outlineView)
    }

    func saveState() {
        saveAllEditors()
        // While the main window closes, its separate windows close too; keep the list from before.
        if !isClosing { Settings.openWindowPaths = documentWindows.compactMap { $0.node?.pathComponents } }
        Settings.expandedPaths = navigator.persistentExpandedPaths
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
        // Not in the middle of typing a title or dragging in a map.
        if mapWindows.contains(where: { $0.map.isBusy }) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.reloadFromDisk() }
            return
        }
        let mapPaths = mapWindows.map { ($0, $0.paths) }
        let expanded = navigator.expandedPaths()
        let selectedPath = navigator.selectedNode?.pathComponents
        let editorPath = editor.node?.pathComponents
        let windowPaths = documentWindows.map { ($0, $0.node?.pathComponents) }
        store.reload()
        navigator.reload(expandedPaths: expanded, select: selectedPath)
        refreshTags()
        if let editorPath, let node = store.root.node(at: editorPath), node.hasFile || editor.node?.hasFile == false {
            editor.rebind(to: node)
        } else if editorPath != nil {
            editor.detach()
            editor.show(navigator.selectedNode)
        }
        for (wc, path) in windowPaths {
            if let path, let node = store.root.node(at: path) {
                wc.editor.rebind(to: node)
                wc.updateTitle()
            } else {
                wc.closeDiscarding()
            }
        }
        mapModel.layout.reconcile(with: store.root)
        for (wc, paths) in mapPaths { wc.restore(paths) }
        saveMapLayout()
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
        saveAllEditors()
        let expanded = navigator.expandedNodes()
        do { try change() } catch { present(error) }
        navigator.rebuild(expanded: expanded, select: node)
        if let node { editor.reloadIfShowing(node) }
        refreshDocumentWindows(after: node)
        refreshTags()
        updateTitle()
        treeChanged()
    }

    // MARK: - Tags

    /// Updates the tag list (and the filtered tree) after documents changed.
    private func refreshTags() {
        _ = store.consumeTagsChanged()
        tagsPanel.update(store.allTags())
        if navigator.isFiltering { navigator.refilter() }
    }

    func tagsSelectionChanged(_ tags: Set<String>) {
        saveAllEditors()
        navigator.setFilter(tags)
        if let selected = navigator.selectedNode, selected !== editor.node { editor.show(selected); updateTitle() }
    }

    func tagsRequestRename(_ tag: String) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Rename tag #\(tag)"
        alert.informativeText = "Every document with this tag is changed (nested tags like #\(tag)/… too)."
        let field = NSTextField(string: tag)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            guard let new = Tags.normalize(field.stringValue) else { NSSound.beep(); return }
            guard new != tag else { return }
            self.changeTag(tag, to: new)
        }
    }

    func tagsRequestDelete(_ tag: String) {
        guard let window else { return }
        let count = store.root.subtree.filter { Tags.matches($0.tags, tag) }.count
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete tag #\(tag)?"
        alert.informativeText = "The tag is removed from \(count) document\(count == 1 ? "" : "s"). The documents stay."
        alert.addButton(withTitle: "Delete Tag")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertFirstButtonReturn { self?.changeTag(tag, to: nil) }
        }
    }

    private func changeTag(_ tag: String, to new: String?) {
        saveAllEditors()
        let changed = store.replaceTag(tag, with: new)
        if let open = editor.node, changed.contains(where: { $0 === open }) { editor.reloadIfShowing(open) }
        refreshTags()
        if let new { tagsPanel.select(new) }
    }

    @objc func addTag(_ sender: Any?) {
        guard let window, editor.node != nil else { NSSound.beep(); return }
        let alert = NSAlert()
        alert.messageText = "Add tag"
        alert.informativeText = "Adds #tag below the title. Use tag/subtag for nested tags."
        let box = NSComboBox(frame: NSRect(x: 0, y: 0, width: 260, height: 26))
        let existing = store.allTags().map(\.name).filter { !editor.currentTags.contains($0) }
        box.addItems(withObjectValues: existing)
        box.completes = true
        box.numberOfVisibleItems = 12
        alert.accessoryView = box
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = box
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            guard let tag = Tags.normalize(box.stringValue) else { NSSound.beep(); return }
            self.editor.addTag(tag)
        }
    }

    @objc func removeTag(_ sender: Any?) {
        guard let window else { return }
        let tags = editor.currentTags.sorted()
        guard !tags.isEmpty else { NSSound.beep(); return }
        let alert = NSAlert()
        alert.messageText = "Remove tag"
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 260, height: 26))
        popup.addItems(withTitles: tags.map { "#" + $0 })
        alert.accessoryView = popup
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.editor.removeTag(tags[popup.indexOfSelectedItem])
        }
    }

    // MARK: - Actions (menu / toolbar)

    @objc func newOutlineDocument(_ sender: Any?) {
        let selected = navigator.selectedNode
        let parent = selected?.parent ?? store.root
        let index = (selected?.indexInParent).map { $0 + 1 } ?? parent.children.count
        createDocument(in: parent, at: index)
    }

    /// A new document at the end of the root folder (the root row's menu).
    @objc func newTopLevelDocument(_ sender: Any?) {
        createDocument(in: store.root, at: store.root.children.count)
    }

    @objc func revealRootInFinder(_ sender: Any?) {
        NSWorkspace.shared.activateFileViewerSelecting([store.root.childrenFolderURL])
    }

    @objc func newChildDocument(_ sender: Any?) {
        let parent = navigator.selectedNode ?? store.root
        createDocument(in: parent, at: parent.children.count)
    }

    private func createDocument(in parent: OutlineNode, at index: Int) {
        var created: OutlineNode?
        let filterTags = navigator.filterTags.sorted()
        performTreeChange(select: nil) {
            let node = try store.createDocument(in: parent, at: index)
            if !filterTags.isEmpty {
                try store.write("# \(node.title)\n" + filterTags.map { "#" + $0 }.joined(separator: " ") + "\n\n", to: node)
            }
            created = node
        }
        refreshTags()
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
        closeEditors(of: node)
        let expanded = navigator.expandedNodes()
        do { try store.delete(node) } catch { present(error) }
        let next: OutlineNode? = parent.children.isEmpty
            ? (parent.isRoot ? nil : parent)
            : parent.children[min(index, parent.children.count - 1)]
        navigator.rebuild(expanded: expanded, select: next)
        refreshTags()
        editor.show(next)
        updateTitle()
        treeChanged()
        window?.makeFirstResponder(navigator.outlineView)
    }

    /// Before a document is deleted: nothing may write it (or a sub-document) back.
    func closeEditors(of node: OutlineNode) {
        if let open = editor.node, open === node || node.isAncestor(of: open) { editor.detach() }
        for wc in documentWindows {
            if let open = wc.node, open === node || node.isAncestor(of: open) { wc.closeDiscarding() }
        }
        for wc in mapWindows { wc.detachEditor(from: node) }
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

    @objc func saveOutlineDocument(_ sender: Any?) { saveAllEditors() }

    // MARK: - Separate windows

    private(set) var documentWindows: [DocumentWindowController] = []
    private var isClosing = false

    func documentWindow(for node: OutlineNode) -> DocumentWindowController? {
        documentWindows.first { $0.node === node }
    }

    /// Saves the main editor and every other window.
    func saveAllEditors() {
        editor.saveNow()
        for wc in documentWindows { wc.editor.saveNow() }
        for wc in mapWindows { wc.editor.saveNow() }
    }

    @objc func openInSeparateWindow(_ sender: Any?) {
        guard let node = navigator.selectedNode ?? editor.node else { NSSound.beep(); return }
        openSeparateWindow(for: node)
    }

    func openSeparateWindow(for node: OutlineNode, activate: Bool = true) {
        if let existing = documentWindow(for: node) {
            existing.showWindow(nil)
            return
        }
        saveAllEditors()
        let wc = DocumentWindowController(node: node, store: store, owner: self)
        wc.cascade(from: documentWindows.last?.window ?? window)
        documentWindows.append(wc)
        if activate { wc.showWindow(nil) } else { wc.window?.orderFront(nil) }
        // The main editor now shows a note for this document.
        if editor.node === node { editor.reload(); updateTitle() }
        for map in mapWindows where map.editor.node === node { map.editor.reload() }
    }

    func documentWindowWillClose(_ wc: DocumentWindowController) {
        documentWindows.removeAll { $0 === wc }
        if let node = wc.node { editingMoved(from: node, to: nil, except: nil) }
    }

    func documentWindow(_ wc: DocumentWindowController, didRename node: OutlineNode) { editorDidRename(node) }
    func documentWindow(_ wc: DocumentWindowController, didSave node: OutlineNode) { editorDidSave(node) }

    /// A document was renamed / saved in another window.
    func editorDidRename(_ node: OutlineNode) {
        navigator.refresh(node)
        if editor.node === node { updateTitle(); editor.updateStatus() }
        treeChanged()
    }

    func editorDidSave(_ node: OutlineNode) {
        navigator.refresh(node)
        if store.consumeTagsChanged() { refreshTags() }
    }

    /// Brings the main window forward with `node` selected in the tree.
    func revealInOutline(_ node: OutlineNode) {
        if navigator.isFiltering, !navigator.isMatching(node) { tagsPanel.clearSelection(nil); navigator.clearSearch(nil) }
        navigator.select(node)
        editor.show(node)
        updateTitle()
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(navigator.outlineView)
    }

    /// After a move or rename: the separate windows re-read their document and update their titles.
    private func refreshDocumentWindows(after node: OutlineNode?) {
        for wc in documentWindows {
            if let node { wc.editor.reloadIfShowing(node) }
            wc.updateTitle()
        }
        if let node { for wc in mapWindows { wc.editor.reloadIfShowing(node) } }
    }

    /// Reopens the separate windows that were open when Outliner quit.
    private func restoreDocumentWindows() {
        let paths = Settings.openWindowPaths
        Settings.openWindowPaths = []
        for path in paths {
            if let node = store.root.node(at: path) { openSeparateWindow(for: node, activate: false) }
        }
        window?.makeKeyAndOrderFront(nil)
    }

    // MARK: - Mind maps

    private(set) var mapModel: MapModel!
    private(set) var mapWindows: [MapWindowController] = []

    /// A mind map with the selected document in the centre.
    @objc func openMindMap(_ sender: Any?) { openMap(root: navigator.selectedNode ?? editor.node ?? store.root) }

    /// A mind map of the whole outline.
    @objc func openFullMindMap(_ sender: Any?) { openMap(root: store.root) }

    func openMap(root: OutlineNode) {
        saveAllEditors()
        if let existing = mapWindows.first(where: { $0.root === root }) { existing.showWindow(nil); return }
        let wc = MapWindowController(root: root, model: mapModel, outliner: self)
        if let last = mapWindows.last?.window {
            wc.window?.setFrameTopLeftPoint(NSPoint(x: last.frame.minX + 30, y: last.frame.maxY - 30))
        }
        mapWindows.append(wc)
        wc.showWindow(nil)
        saveMapLayout()
    }

    func mapWindowWillClose(_ wc: MapWindowController) {
        saveMapLayout()
        mapWindows.removeAll { $0 === wc }
    }

    /// The separate window or mind map (other than `except`) in which the document is being edited.
    func windowEditing(_ node: OutlineNode, except: MapWindowController? = nil) -> NSWindowController? {
        documentWindow(for: node) ?? mapWindows.first { $0 !== except && $0.editor.editableNode === node }
    }

    /// A window stopped editing `old` and now edits `new`: the others show the text or the note.
    func editingMoved(from old: OutlineNode?, to new: OutlineNode?, except: MapWindowController?) {
        let editors = [editor] + mapWindows.filter { $0 !== except }.map(\.editor)
        for e in editors { if let node = e.node, node === old || node === new { e.reload() } }
    }

    /// Runs a change made in a mind map and updates the main window and all maps. Returns the node to select.
    func changeTree(_ body: () throws -> OutlineNode?) throws -> OutlineNode? {
        saveAllEditors()
        let expanded = navigator.expandedNodes()
        let selected = navigator.selectedNode
        defer {
            let keep = selected.flatMap { mapModel.contains($0) ? $0 : nil }
            navigator.rebuild(expanded: expanded, select: keep)
            if editor.node == nil { editor.show(keep) }
            refreshTags()
            updateTitle()
            treeChanged()
        }
        let result = try body()
        if let result {
            editor.reloadIfShowing(result)
            refreshDocumentWindows(after: result)
        }
        return result
    }

    /// Call after documents were added, renamed, moved or deleted.
    private func treeChanged() {
        mapModel.layout.reconcile(with: store.root)
        for wc in mapWindows { wc.treeChanged() }
        saveMapLayout()
    }

    /// Nodes were folded: maps that show the same documents follow.
    func mapLayoutChanged(by source: MapWindowController) {
        for wc in mapWindows where wc !== source { wc.treeChanged() }
        saveMapLayout()
    }

    /// Nothing is written until the first mind map is opened.
    private func saveMapLayout() {
        guard !mapWindows.isEmpty || FileManager.default.fileExists(atPath: mapModel.layout.url.path) else { return }
        do { try mapModel.layout.save() } catch { NSLog("Could not save the mind map layout: %@", error.localizedDescription) }
    }

    // MARK: - Copy & paste documents

    /// The document the copy/mail commands act on.
    private var actionNode: OutlineNode? { navigator.selectedNode ?? editor.node }

    /// ⌘C while the navigator has focus (the editor handles its own ⌘C).
    @objc func copy(_ sender: Any?) { copyDocument(sender) }

    /// ⌘V while the navigator has focus.
    @objc func paste(_ sender: Any?) { pasteDocument(sender) }

    @objc func copyDocument(_ sender: Any?) {
        guard let node = actionNode else { NSSound.beep(); return }
        saveAllEditors()
        Exporter.copy(node, store: store)
    }

    @objc func pasteDocument(_ sender: Any?) { pasteDocuments(asChild: false) }
    @objc func pasteAsChildDocument(_ sender: Any?) { pasteDocuments(asChild: true) }

    @objc func duplicateDocument(_ sender: Any?) {
        guard let node = navigator.selectedNode, let parent = node.parent, let index = node.indexInParent else {
            NSSound.beep(); return
        }
        var copy: OutlineNode?
        performTreeChange(select: nil) {
            copy = try store.copyDocument(from: node.fileURL, to: parent, at: index + 1)
        }
        if let copy { navigator.select(copy); editor.show(copy); updateTitle() }
    }

    private var pasteboardHasDocument: Bool {
        let pb = NSPasteboard.general
        if pb.string(forType: Exporter.nodePasteboardType) != nil { return true }
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           urls.contains(where: { $0.pathExtension.lowercased() == "md" }) { return true }
        return pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    /// Pastes an Outliner document, .md files from Finder, or plain text as new document(s).
    private func pasteDocuments(asChild: Bool) {
        let pb = NSPasteboard.general
        let selected = navigator.selectedNode
        let parent = asChild ? (selected ?? store.root) : (selected?.parent ?? store.root)
        var index = asChild ? parent.children.count : (selected?.indexInParent).map { $0 + 1 } ?? parent.children.count
        var created: [OutlineNode] = []
        performTreeChange(select: nil) {
            if let path = pb.string(forType: Exporter.nodePasteboardType) {
                created.append(try store.copyDocument(from: URL(fileURLWithPath: path), to: parent, at: index))
            } else if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
                      case let docs = urls.filter({ $0.pathExtension.lowercased() == "md" }), !docs.isEmpty {
                for url in docs {
                    created.append(try store.copyDocument(from: url, to: parent, at: index))
                    index += 1
                }
            } else if let text = pb.string(forType: .string), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                created.append(try store.createDocument(fromText: text, in: parent, at: index))
            } else {
                NSSound.beep()
            }
        }
        guard let first = created.first else { return }
        navigator.select(first)
        editor.show(first)
        updateTitle()
        window?.makeFirstResponder(navigator.outlineView)
    }

    // MARK: - Mail & share

    @objc func mailDocument(_ sender: Any?) {
        guard let node = actionNode else { NSSound.beep(); return }
        saveAllEditors()
        sendMail(subject: node.title, items: [Exporter.richText(node, store: store)])
    }

    @objc func mailDocumentAsAttachments(_ sender: Any?) {
        guard let node = actionNode else { NSSound.beep(); return }
        saveAllEditors()
        let files = Exporter.documentFiles(node, store: store) + Exporter.imageFiles(node, store: store)
        sendMail(subject: node.title, items: files)
    }

    private func sendMail(subject: String, items: [Any]) {
        guard let service = NSSharingService(named: .composeEmail), service.canPerform(withItems: items) else {
            let alert = NSAlert()
            alert.messageText = "Mail is not available"
            alert.informativeText = "Set up an account in the Mail app, or use the Share button to send the document another way."
            if let window { alert.beginSheetModal(for: window) }
            return
        }
        service.subject = subject
        service.perform(withItems: items)
    }

    // Share: each target gets content it can show the images with.

    private enum ShareTarget: Equatable {
        case mail, messages, notes, airDrop, savePDF, more
        case service(String)   // other share extensions (Notes, …) by title
    }

    private final class ShareChoice: NSObject {
        let target: ShareTarget
        init(_ target: ShareTarget) { self.target = target }
    }

    /// Fills a menu with the share targets (rebuilt each time it opens).
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ symbol: String?, _ image: NSImage?, _ target: ShareTarget) {
            let item = NSMenuItem(title: title, action: #selector(shareChosen(_:)), keyEquivalent: "")
            item.target = self
            item.image = image ?? symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
            item.image?.size = NSSize(width: 16, height: 16)
            item.representedObject = ShareChoice(target)
            menu.addItem(item)
        }
        let mail = NSSharingService(named: .composeEmail)
        let messages = NSSharingService(named: .composeMessage)
        let airDrop = NSSharingService(named: .sendViaAirDrop)
        let notes = NSSharingService(named: Self.notesService)
        add("Mail (images inline)", "envelope", mail?.image, .mail)
        add("Messages (text + images)", "message", messages?.image, .messages)
        add("Notes (images inline)", "note.text", notes?.image, .notes)
        add("AirDrop (PDF)", "airplayaudio", airDrop?.image, .airDrop)

        let known = Set([mail?.title, messages?.title, airDrop?.title, notes?.title].compactMap { $0 })
        let probe: [Any] = [NSAttributedString(string: "Outliner")]
        let others = NSSharingService.sharingServices(forItems: probe).filter { !known.contains($0.title) }
        if !others.isEmpty {
            menu.addItem(.separator())
            for service in others { add(service.title, nil, service.image, .service(service.title)) }
        }
        menu.addItem(.separator())
        add("Save as PDF…", "doc.richtext", nil, .savePDF)
        add("More…", "ellipsis.circle", nil, .more)
    }

    @objc private func shareChosen(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? ShareChoice, let node = actionNode else { NSSound.beep(); return }
        saveAllEditors()
        do {
            switch choice.target {
            case .mail:
                sendMail(subject: node.title, items: [Exporter.richText(node, store: store)])
            case .messages:
                let items: [Any] = [Exporter.plainTextWithoutImages(node, store: store)] + Exporter.imageFiles(node, store: store)
                perform(.composeMessage, items: items, subject: node.title)
            case .notes:
                let html = Exporter.notesHTML(node, store: store)
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    do { try NotesImporter.createNote(html: html) } catch {
                        DispatchQueue.main.async { self?.present(error) }
                    }
                }
            case .airDrop:
                perform(.sendViaAirDrop, items: [try Exporter.pdf(node, store: store)], subject: node.title)
            case .service(let title):
                // Rich text drops its pictures here, so the image files go along as items.
                let rich = Exporter.richText(node, store: store)
                let items: [Any] = [rich] + Exporter.imageFiles(node, store: store)
                guard let service = NSSharingService.sharingServices(forItems: [rich]).first(where: { $0.title == title })
                else { NSSound.beep(); return }
                service.subject = node.title
                service.perform(withItems: service.canPerform(withItems: items) ? items : [rich])
            case .savePDF:
                savePDF(node)
            case .more:
                let pdf = try Exporter.pdf(node, store: store)
                let picker = NSSharingServicePicker(items: [pdf])
                if let view = window?.contentView {
                    picker.show(relativeTo: NSRect(x: view.bounds.maxX - 120, y: view.bounds.maxY - 4, width: 1, height: 1),
                                of: view, preferredEdge: .minY)
                }
            }
        } catch {
            present(error)
        }
    }

    private static let notesService = NSSharingService.Name("com.apple.Notes.SharingExtension")

    private func perform(_ name: NSSharingService.Name, items: [Any], subject: String) {
        guard let service = NSSharingService(named: name), service.canPerform(withItems: items) else {
            NSSound.beep(); return
        }
        service.subject = subject
        service.perform(withItems: items)
    }

    private func savePDF(_ node: OutlineNode) {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = node.title + ".pdf"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            do {
                try? FileManager.default.removeItem(at: url)
                try Exporter.writePDF(node, store: self.store, to: url)
            } catch {
                self.present(error)
            }
        }
    }

    func makeShareMenu() -> NSMenu {
        let menu = NSMenu(title: "Share")
        menu.delegate = self
        return menu
    }

    // MARK: - Manual

    private static let manualTitle = "Outliner Manual"

    /// The manual bundled in the app (Contents/Resources/Manual/Outliner Manual.md + its chapter folder).
    private var bundledManual: URL? {
        let url = Bundle.main.resourceURL?.appendingPathComponent("Manual/\(Self.manualTitle).md")
        return url.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    /// Puts the manual at the top of a root folder the first time Outliner opens it.
    private func installManualIfNeeded() {
        let root = store.root.childrenFolderURL
        guard !Settings.manualInstalled(in: root), let manual = bundledManual else { return }
        if store.root.children.contains(where: { $0.title == Self.manualTitle }) == false {
            _ = try? store.copyDocument(from: manual, to: store.root, at: 0)
        }
        Settings.setManualInstalled(in: root)
    }

    /// Help › Outliner Manual: select it, or put it back if it was deleted.
    @objc func showManual(_ sender: Any?) {
        if let existing = store.root.children.first(where: { $0.title == Self.manualTitle }) {
            if navigator.isFiltering { tagsPanel.clearSelection(nil); navigator.clearSearch(nil) }
            navigator.select(existing)
            editor.show(existing)
            updateTitle()
            return
        }
        guard let manual = bundledManual else { NSSound.beep(); return }
        if navigator.isFiltering { tagsPanel.clearSelection(nil); navigator.clearSearch(nil) }
        var node: OutlineNode?
        performTreeChange(select: nil) {
            node = try store.copyDocument(from: manual, to: store.root, at: 0)
        }
        if let node {
            navigator.rebuild(expanded: navigator.expandedNodes() + [node], select: node)
            editor.show(node)
            updateTitle()
        }
    }

    // MARK: - Import Markdown files

    @objc func importMarkdownFiles(_ sender: Any?) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [UTType(filenameExtension: "md")!, UTType(filenameExtension: "markdown") ?? .plainText, .folder]
        panel.message = "Choose Markdown files or folders to import. Images they link to are copied too."
        panel.prompt = "Import"

        let selected = navigator.selectedNode
        let popup = NSPopUpButton()
        popup.addItem(withTitle: selected.map { "Below “\($0.title)”" } ?? "At the end")
        if let selected { popup.addItem(withTitle: "Inside “\(selected.title)”") }
        popup.addItem(withTitle: "At the top level")
        let label = NSTextField(labelWithString: "Import:")
        let row = NSStackView(views: [label, popup])
        row.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        panel.accessoryView = row
        panel.isAccessoryViewDisclosed = true

        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK else { return }
            let choice = popup.titleOfSelectedItem ?? ""
            let parent: OutlineNode, index: Int
            if choice.hasPrefix("Inside"), let selected {
                (parent, index) = (selected, selected.children.count)
            } else if choice.hasPrefix("Below"), let selected, let p = selected.parent, let i = selected.indexInParent {
                (parent, index) = (p, i + 1)
            } else {
                (parent, index) = (self.store.root, self.store.root.children.count)
            }
            self.importFiles(panel.urls, into: parent, at: index)
        }
    }

    /// Imports .md files / folders (menu or Finder drop) and selects the first one.
    func importFiles(_ urls: [URL], into parent: OutlineNode, at index: Int) {
        let sources = urls.filter { url in
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
            return isDir.boolValue || ["md", "markdown"].contains(url.pathExtension.lowercased())
        }
        guard !sources.isEmpty else { NSSound.beep(); return }
        var created: [OutlineNode] = []
        var position = min(index, parent.children.count)
        performTreeChange(select: nil) {
            for url in sources {
                created.append(try store.importMarkdown(from: url, to: parent, at: position))
                position += 1
            }
        }
        guard let first = created.first else { return }
        navigator.select(first)
        editor.show(first)
        updateTitle()
        let total = created.reduce(0) { $0 + $1.subtree.count }
        editor.updateStatus(warning: nil)
        if total > 1 { editor.updateStatus(info: "Imported \(total) documents.") }
    }

    func navigator(_ nav: NavigatorViewController, importFiles urls: [URL], into parent: OutlineNode?, at index: Int) {
        let target = parent ?? store.root
        importFiles(urls, into: target, at: index < 0 ? target.children.count : index)
    }

    // MARK: - Import from Apple Notes

    private var importController: ImportNotesController?

    @objc func importFromNotes(_ sender: Any?) {
        guard let window, importController == nil else { return }
        saveAllEditors()
        let selected = navigator.selectedNode
        let controller = ImportNotesController(selectedTitle: selected?.title)
        importController = controller
        controller.onCancel = { [weak self] in self?.endImportSheet() }
        controller.onImport = { [weak self] accounts, notes, intoSelected in
            guard let self else { return }
            self.endImportSheet()
            let target = intoSelected ? (selected ?? self.store.root) : self.store.root
            self.finishImport(accounts: accounts, notes: notes, into: target)
        }
        window.beginSheet(controller.window!)
        controller.loadFolders()
    }

    private func endImportSheet() {
        if let sheet = importController?.window { window?.endSheet(sheet) }
        importController = nil
    }

    private func finishImport(accounts: [NotesFolder], notes: [String: [ImportedNote]], into target: OutlineNode) {
        let expanded = navigator.expandedNodes()
        var summary = NotesImporter.Summary()
        var failure: Error?
        do {
            summary = try NotesImporter.write(accounts: accounts, notes: notes, into: target, store: store)
        } catch {
            failure = error
        }
        navigator.rebuild(expanded: expanded + (target.isRoot ? [] : [target]), select: summary.firstCreated)
        refreshTags()
        if let first = summary.firstCreated { editor.show(first) }
        updateTitle()
        treeChanged()

        guard let window else { return }
        let alert = NSAlert()
        if let failure {
            alert.alertStyle = .warning
            alert.messageText = "The import stopped early"
            alert.informativeText = "\(failure.localizedDescription)\n\nImported so far: \(summary.notes) notes in \(summary.folders) folders."
        } else {
            alert.messageText = "Imported \(summary.notes) note\(summary.notes == 1 ? "" : "s") in \(summary.folders) folder\(summary.folders == 1 ? "" : "s")"
            var info: [String] = []
            if summary.images > 0 { info.append("\(summary.images) image\(summary.images == 1 ? "" : "s") imported.") }
            if summary.skippedLocked > 0 {
                info.append("\(summary.skippedLocked) locked note\(summary.skippedLocked == 1 ? " was" : "s were") skipped.")
            }
            info.append("Your notes in Apple Notes were not changed.")
            alert.informativeText = info.joined(separator: " ")
        }
        alert.beginSheetModal(for: window)
    }

    @objc func moveDocumentUp(_ sender: Any?) { move(.up) }
    @objc func moveDocumentDown(_ sender: Any?) { move(.down) }
    @objc func moveDocumentLeft(_ sender: Any?) { move(.left) }
    @objc func moveDocumentRight(_ sender: Any?) { move(.right) }

    /// ⌃⇥: jump between the document tree and the document (the tag list is skipped).
    @objc func switchFocus(_ sender: Any?) {
        guard let window else { return }
        if window.firstResponder === editor.textView {
            saveAllEditors()
            if let node = editor.node, navigator.selectedNode !== node { navigator.select(node) }
            window.makeFirstResponder(navigator.outlineView)
        } else if editor.node != nil {
            editor.focus()
        } else {
            window.makeFirstResponder(navigator.outlineView)
        }
    }

    @objc func focusNavigator(_ sender: Any?) { window?.makeFirstResponder(navigator.outlineView) }
    @objc func focusEditor(_ sender: Any?) { editor.focus() }

    private func move(_ direction: MoveDirection) {
        if navigator.isFiltering {
            NSSound.beep()
            editor.updateStatus(warning: "Moving is off while the tree is filtered (search or tags). Clear the search / tag selection to move documents.")
            return
        }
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
        case #selector(openInSeparateWindow(_:)):
            return (selected ?? editor.node) != nil
        case #selector(moveDocumentUp(_:)) where navigator.isFiltering:
            return false
        case #selector(moveDocumentUp(_:)):
            return (selected?.indexInParent ?? 0) > 0
        case #selector(moveDocumentDown(_:)) where navigator.isFiltering:
            return false
        case #selector(moveDocumentDown(_:)):
            guard let s = selected, let i = s.indexInParent else { return false }
            return i < s.parent!.children.count - 1
        case #selector(moveDocumentLeft(_:)) where navigator.isFiltering:
            return false
        case #selector(moveDocumentLeft(_:)):
            return selected?.parent?.isRoot == false
        case #selector(moveDocumentRight(_:)) where navigator.isFiltering:
            return false
        case #selector(moveDocumentRight(_:)):
            return (selected?.indexInParent ?? 0) > 0
        case #selector(copy(_:)), #selector(duplicateDocument(_:)):
            return selected != nil
        case #selector(copyDocument(_:)), #selector(mailDocument(_:)), #selector(mailDocumentAsAttachments(_:)):
            return actionNode != nil
        case #selector(paste(_:)), #selector(pasteDocument(_:)), #selector(pasteAsChildDocument(_:)):
            return pasteboardHasDocument
        case #selector(addTag(_:)):
            return editor.editableNode != nil
        case #selector(removeTag(_:)):
            return !editor.currentTags.isEmpty
        case #selector(saveOutlineDocument(_:)):
            return editor.node != nil || !documentWindows.isEmpty || !mapWindows.isEmpty
        case #selector(focusEditor(_:)):
            return editor.editableNode != nil
        default:
            return true
        }
    }

    // MARK: - NavigatorDelegate

    func navigator(_ nav: NavigatorViewController, didSelect node: OutlineNode?) {
        editor.show(node)
        updateTitle()
        editor.highlight(terms: navigator.searchTerms)
    }

    func navigator(_ nav: NavigatorViewController, move direction: MoveDirection) {
        move(direction)
    }

    func navigator(_ nav: NavigatorViewController, openMindMapWithRoot node: OutlineNode) {
        openMap(root: node)
    }

    func navigator(_ nav: NavigatorViewController, moveNode node: OutlineNode, to parent: OutlineNode, at index: Int) {
        performTreeChange(select: node) {
            try store.move(node, to: parent, at: index)
        }
    }

    func navigator(_ nav: NavigatorViewController, rename node: OutlineNode, to title: String) -> Bool {
        saveAllEditors()
        do {
            try store.rename(node, to: title, uniquify: false)
        } catch {
            present(error)
            return false
        }
        store.syncTitleLine(of: node)
        navigator.refresh(node)
        editor.reloadIfShowing(node)
        refreshDocumentWindows(after: node)
        updateTitle()
        treeChanged()
        return true
    }

    func navigatorRequestsEditorFocus(_ nav: NavigatorViewController) { editor.focus() }

    func navigatorSearchChanged(_ nav: NavigatorViewController) {
        saveAllEditors()
    }

    @objc func searchDocuments(_ sender: Any?) {
        if sidebarCollapsed { split.toggleSidebar(nil) }
        navigator.focusSearch()
    }

    private var sidebarCollapsed: Bool { split.splitViewItems.first?.isCollapsed ?? false }

    func navigatorRequestsDelete(_ nav: NavigatorViewController) { deleteOutlineDocument(nil) }

    func navigatorExpansionChanged(_ nav: NavigatorViewController) {
        Settings.expandedPaths = navigator.persistentExpandedPaths
    }

    // MARK: - EditorDelegate

    func editor(_ editor: EditorViewController, didRename node: OutlineNode) {
        navigator.refresh(node)
        updateTitle()
        treeChanged()
    }

    func editor(_ editor: EditorViewController, didSave node: OutlineNode) {
        navigator.refresh(node)
        if store.consumeTagsChanged() { refreshTags() }
    }

    func editorRequestsNavigatorFocus(_ editor: EditorViewController) {
        saveAllEditors()
        if let node = editor.node { navigator.select(node) }
        window?.makeFirstResponder(navigator.outlineView)
    }

    // MARK: - Window

    func windowWillClose(_ notification: Notification) {
        saveState()
        isClosing = true
        // The app quits with its main window; the separate windows close with it.
        for wc in documentWindows { wc.window?.close() }
        for wc in mapWindows { wc.window?.close() }
    }
    func windowDidResignKey(_ notification: Notification) { saveAllEditors() }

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
        ToolItem(id: .init("tag"), label: "Add Tag", tip: "Add a tag to the document (⇧⌘T)",
                 symbol: "tag", action: #selector(addTag(_:))),
        ToolItem(id: .init("mail"), label: "Mail", tip: "Send the document by mail (⇧⌘M)",
                 symbol: "envelope", action: #selector(mailDocument(_:))),
        ToolItem(id: .init("importNotes"), label: "Import Notes", tip: "Import from Apple Notes",
                 symbol: "square.and.arrow.down", action: #selector(importFromNotes(_:))),
        ToolItem(id: .init("separateWindow"), label: "Separate Window", tip: "Open the document in a separate window (⌘O)",
                 symbol: "macwindow.badge.plus", action: #selector(openInSeparateWindow(_:))),
        ToolItem(id: .init("mindMap"), label: "Mind Map", tip: "Open a mind map with the selected document in the centre (⌃⌘M)",
                 symbol: "point.3.connected.trianglepath.dotted", action: #selector(openMindMap(_:))),
        ToolItem(id: .init("reveal"), label: "Show in Finder", tip: "Show the file in Finder (⇧⌘R)",
                 symbol: "folder", action: #selector(revealInFinder(_:))),
    ]

    private static let shareItem = NSToolbarItem.Identifier("share")

    private static func ids(_ names: String...) -> [NSToolbarItem.Identifier] { names.map { .init($0) } }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator] + Self.ids("new", "newChild", "delete") + [.space]
            + Self.ids("up", "down", "outdent", "indent") + [.flexibleSpace] + Self.ids("tag", "mail") + [Self.shareItem] + Self.ids("separateWindow", "mindMap", "importNotes", "reveal")
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .space, .flexibleSpace, Self.shareItem] + Self.toolItems.map(\.id)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if id == Self.shareItem {
            let share = NSMenuToolbarItem(itemIdentifier: id)
            share.label = "Share"
            share.toolTip = "Share the document with its images"
            share.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: "Share")
            share.menu = makeShareMenu()
            share.showsIndicator = false
            return share
        }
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

/// Main window and mind maps: catches ⌃⇥ / ⌃⇧⇥ before text views or tables use it.
final class OutlinerWindow: NSWindow {
    var onControlTab: (() -> Void)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 48,
           event.modifierFlags.intersection([.control, .command, .option]) == .control,
           let onControlTab {
            onControlTab()
            return
        }
        super.sendEvent(event)
    }
}
