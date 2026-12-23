import AppKit

/// A document opened in a window of its own ("Open in Separate Window").
/// Several can be open at once; the main window keeps them in step with the tree.
final class DocumentWindowController: NSWindowController, NSWindowDelegate, EditorDelegate {
    let editor = EditorViewController()
    private weak var mainWindow: MainWindowController?

    var node: OutlineNode? { editor.node }

    init(node: OutlineNode, store: DocumentStore, owner: MainWindowController) {
        self.mainWindow = owner
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 640),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.minSize = NSSize(width: 420, height: 300)
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        super.init(window: window)

        editor.store = store
        editor.delegate = self
        window.contentViewController = editor
        window.setContentSize(NSSize(width: 760, height: 640))
        window.delegate = self
        editor.show(node)
        updateTitle()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Places the window a bit below and right of `other` (or of the last separate window).
    func cascade(from other: NSWindow?) {
        guard let window else { return }
        if let other {
            let topLeft = NSPoint(x: other.frame.minX + 40, y: other.frame.maxY - 40)
            window.setFrameTopLeftPoint(topLeft)
        } else {
            window.center()
        }
    }

    func updateTitle() {
        guard let window else { return }
        if let node = editor.node {
            window.title = node.title
            window.subtitle = node.parent.map { $0.isRoot ? "" : $0.pathComponents.joined(separator: " › ") } ?? ""
            window.representedURL = node.hasFile ? node.fileURL : nil
        } else {
            window.title = "Outliner"
            window.subtitle = ""
        }
    }

    /// The document was deleted or vanished: close without writing it back.
    func closeDiscarding() {
        editor.detach()
        window?.close()
    }

    // MARK: Menu actions (this window is first in the responder chain)

    @objc func saveOutlineDocument(_ sender: Any?) { editor.saveNow() }

    @objc func revealInFinder(_ sender: Any?) {
        guard let node = editor.node else { return }
        NSWorkspace.shared.activateFileViewerSelecting([node.hasFile ? node.fileURL : node.childrenFolderURL])
    }

    /// Shows the document in the main window's tree.
    @objc func showInOutline(_ sender: Any?) {
        guard let node = editor.node else { return }
        editor.saveNow()
        mainWindow?.revealInOutline(node)
    }

    // MARK: NSWindowDelegate

    func windowDidResignKey(_ notification: Notification) { editor.saveNow() }

    func windowWillClose(_ notification: Notification) {
        editor.saveNow()
        mainWindow?.documentWindowWillClose(self)
    }

    // MARK: EditorDelegate

    func editor(_ editor: EditorViewController, didRename node: OutlineNode) {
        updateTitle()
        mainWindow?.documentWindow(self, didRename: node)
    }

    func editor(_ editor: EditorViewController, didSave node: OutlineNode) {
        mainWindow?.documentWindow(self, didSave: node)
    }

    func editorRequestsNavigatorFocus(_ editor: EditorViewController) { showInOutline(nil) }
}
