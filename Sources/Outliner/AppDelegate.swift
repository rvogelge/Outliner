import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var mainWindow: MainWindowController?
    private var settingsWindow: SettingsWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let controller = MainWindowController()
        mainWindow = controller
        NSApp.mainMenu = buildMainMenu()
        controller.showWindow(nil)
        NSApp.activate()
    }

    func applicationWillTerminate(_ notification: Notification) {
        mainWindow?.saveState()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    @objc func showSettings(_ sender: Any?) {
        if settingsWindow == nil { settingsWindow = SettingsWindowController() }
        settingsWindow?.showWindow(nil)
        settingsWindow?.window?.makeKeyAndOrderFront(nil)
    }

    @objc func showKeyboardShortcuts(_ sender: Any?) {
        KeyboardShortcutsWindowController.shared.showWindow(nil)
    }

    // MARK: - Menus

    private func buildMainMenu() -> NSMenu {
        let main = NSMenu()

        // App
        let app = submenu(main, "Outliner")
        app.addItem(withTitle: "About Outliner", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(item("Settings…", #selector(showSettings(_:)), ",", target: self))
        app.addItem(.separator())
        let services = NSMenu()
        let servicesItem = app.addItem(withTitle: "Services", action: nil, keyEquivalent: "")
        servicesItem.submenu = services
        NSApp.servicesMenu = services
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Outliner", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        app.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit Outliner", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        // File
        let file = submenu(main, "File")
        file.addItem(item("New Document", #selector(MainWindowController.newOutlineDocument(_:)), "n"))
        file.addItem(item("New Child Document", #selector(MainWindowController.newChildDocument(_:)), "+"))
        file.addItem(.separator())
        file.addItem(item("Open in Separate Window", #selector(MainWindowController.openInSeparateWindow(_:)), "o"))
        file.addItem(item("Open as Mind Map", #selector(MainWindowController.openMindMap(_:)), "m", [.command, .control]))
        file.addItem(item("Mind Map of All Documents", #selector(MainWindowController.openFullMindMap(_:)), ""))
        file.addItem(item("Show in Outline", #selector(DocumentWindowController.showInOutline(_:)), "l", [.command, .shift]))
        file.addItem(.separator())
        file.addItem(item("Import Markdown Files…", #selector(MainWindowController.importMarkdownFiles(_:)), "o", [.command, .shift]))
        file.addItem(item("Import from Apple Notes…", #selector(MainWindowController.importFromNotes(_:)), "i", [.command, .shift]))
        file.addItem(.separator())
        file.addItem(item("Save", #selector(MainWindowController.saveOutlineDocument(_:)), "s"))
        file.addItem(item("Rename…", #selector(MainWindowController.renameOutlineDocument(_:)), ""))
        file.addItem(item("Reveal in Finder", #selector(MainWindowController.revealInFinder(_:)), "r", [.command, .shift]))
        file.addItem(.separator())
        file.addItem(item("Delete Document…", #selector(MainWindowController.deleteOutlineDocument(_:)), "-"))
        file.addItem(.separator())
        file.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        // Edit
        let edit = submenu(main, "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(item("Redo", Selector(("redo:")), "z", [.command, .shift]))
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        let findItem = edit.addItem(withTitle: "Find", action: nil, keyEquivalent: "")
        let find = NSMenu(title: "Find")
        findItem.submenu = find
        find.addItem(findAction("Find…", .showFindInterface, "f"))
        find.addItem(findAction("Find and Replace…", .showReplaceInterface, "f", [.command, .option]))
        find.addItem(findAction("Find Next", .nextMatch, "g"))
        find.addItem(findAction("Find Previous", .previousMatch, "g", [.command, .shift]))
        find.addItem(findAction("Use Selection for Find", .setSearchString, "e"))
        let spellingItem = edit.addItem(withTitle: "Spelling and Grammar", action: nil, keyEquivalent: "")
        let spelling = NSMenu(title: "Spelling and Grammar")
        spellingItem.submenu = spelling
        spelling.addItem(withTitle: "Show Spelling and Grammar", action: #selector(NSText.showGuessPanel(_:)), keyEquivalent: ":")
        spelling.addItem(withTitle: "Check Document Now", action: #selector(NSText.checkSpelling(_:)), keyEquivalent: ";")
        spelling.addItem(withTitle: "Check Spelling While Typing", action: #selector(NSTextView.toggleContinuousSpellChecking(_:)), keyEquivalent: "")

        // Format
        let format = submenu(main, "Format")
        format.addItem(item("Bold", #selector(MarkdownTextView.formatBold(_:)), "b"))
        format.addItem(item("Italic", #selector(MarkdownTextView.formatItalic(_:)), "i"))
        format.addItem(item("Strikethrough", #selector(MarkdownTextView.formatStrikethrough(_:)), "x", [.command, .shift]))
        format.addItem(item("Inline Code", #selector(MarkdownTextView.formatInlineCode(_:)), "c", [.command, .shift]))
        format.addItem(item("Link…", #selector(MarkdownTextView.formatLink(_:)), "k"))
        format.addItem(item("Insert Image…", #selector(MarkdownTextView.insertImage(_:)), "i", [.command, .option]))
        format.addItem(.separator())
        format.addItem(item("Body Text", #selector(MarkdownTextView.formatHeading(_:)), "0", tag: 0))
        for level in 1...3 {
            format.addItem(item("Heading \(level)", #selector(MarkdownTextView.formatHeading(_:)), "\(level)", tag: level))
        }
        format.addItem(.separator())
        format.addItem(item("Bulleted List", #selector(MarkdownTextView.formatBulletList(_:)), "8", [.command, .shift]))
        format.addItem(item("Numbered List", #selector(MarkdownTextView.formatNumberedList(_:)), "7", [.command, .shift]))
        format.addItem(item("Task List", #selector(MarkdownTextView.formatTaskList(_:)), "9", [.command, .shift]))
        format.addItem(item("Quote", #selector(MarkdownTextView.formatQuote(_:)), "'"))
        format.addItem(item("Code Block", #selector(MarkdownTextView.formatCodeBlock(_:)), "c", [.command, .option]))

        // Outline
        let outline = submenu(main, "Outline")
        outline.addItem(item("Move Up   (⌘↑ in Navigator)", #selector(MainWindowController.moveDocumentUp(_:)), ""))
        outline.addItem(item("Move Down   (⌘↓ in Navigator)", #selector(MainWindowController.moveDocumentDown(_:)), ""))
        outline.addItem(item("Move Out a Level   (⌘← in Navigator)", #selector(MainWindowController.moveDocumentLeft(_:)), ""))
        outline.addItem(item("Move In a Level   (⌘→ in Navigator)", #selector(MainWindowController.moveDocumentRight(_:)), ""))
        outline.addItem(.separator())
        outline.addItem(item("Add Tag…", #selector(MainWindowController.addTag(_:)), "t", [.command, .shift]))
        outline.addItem(item("Remove Tag…", #selector(MainWindowController.removeTag(_:)), ""))
        outline.addItem(.separator())
        outline.addItem(item("Copy Document", #selector(MainWindowController.copyDocument(_:)), "c", [.command, .control]))
        outline.addItem(item("Paste Document", #selector(MainWindowController.pasteDocument(_:)), "v", [.command, .control]))
        outline.addItem(item("Paste as Child Document", #selector(MainWindowController.pasteAsChildDocument(_:)), "v", [.command, .option]))
        outline.addItem(item("Duplicate Document", #selector(MainWindowController.duplicateDocument(_:)), "d"))
        outline.addItem(.separator())
        outline.addItem(item("Send by Mail…", #selector(MainWindowController.mailDocument(_:)), "m", [.command, .shift]))
        outline.addItem(item("Send as Attachments…", #selector(MainWindowController.mailDocumentAsAttachments(_:)), ""))
        let shareItem = outline.addItem(withTitle: "Share", action: nil, keyEquivalent: "")
        shareItem.submenu = mainWindow?.makeShareMenu() ?? NSMenu(title: "Share")
        outline.addItem(.separator())
        outline.addItem(item("Search Documents", #selector(MainWindowController.searchDocuments(_:)), "f", [.command, .shift]))
        outline.addItem(item("Switch Navigator / Document", #selector(MainWindowController.switchFocus(_:)), "\t", [.control]))
        outline.addItem(item("Go to Navigator", #selector(MainWindowController.focusNavigator(_:)), "1", [.command, .option]))
        outline.addItem(item("Go to Document", #selector(MainWindowController.focusEditor(_:)), "2", [.command, .option]))

        // View
        let view = submenu(main, "View")
        view.addItem(item("Show/Hide Navigator (Document in Mind Map)", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control]))
        view.addItem(.separator())
        view.addItem(item("Zoom Mind Map In", #selector(MapWindowController.zoomMapIn(_:)), "+", [.command, .option]))
        view.addItem(item("Zoom Mind Map Out", #selector(MapWindowController.zoomMapOut(_:)), "-", [.command, .option]))
        view.addItem(item("Actual Size", #selector(MapWindowController.actualMapSize(_:)), "0", [.command, .option]))
        view.addItem(item("Fit Mind Map in Window", #selector(MapWindowController.fitMap(_:)), "9", [.command, .option]))
        view.addItem(.separator())
        view.addItem(item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]))

        // Window
        let window = submenu(main, "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        window.addItem(.separator())
        window.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        NSApp.windowsMenu = window

        // Help
        let help = submenu(main, "Help")
        help.addItem(item("Outliner Manual", #selector(MainWindowController.showManual(_:)), "?"))
        help.addItem(item("Keyboard Shortcuts", #selector(showKeyboardShortcuts(_:)), "k", [.command, .option], target: self))
        NSApp.helpMenu = help

        return main
    }

    private func submenu(_ main: NSMenu, _ title: String) -> NSMenu {
        let menu = NSMenu(title: title)
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        main.addItem(item)
        return menu
    }

    private func item(_ title: String, _ action: Selector, _ key: String,
                      _ mods: NSEvent.ModifierFlags = [.command], tag: Int = 0, target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = mods
        item.tag = tag
        item.target = target
        return item
    }

    private func findAction(_ title: String, _ action: NSTextFinder.Action, _ key: String,
                            _ mods: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
        item(title, #selector(NSResponder.performTextFinderAction(_:)), key, mods, tag: action.rawValue)
    }
}
