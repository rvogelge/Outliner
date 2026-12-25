import AppKit

/// Help › Keyboard Shortcuts (⌥⌘K): every key in one window, with a search field.
///
/// Keys that only work in one place (arrows, Tab, Esc…) are listed here; the menu shortcuts are read
/// from the main menu each time the window opens, so they are always the ones in use.
final class KeyboardShortcutsWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate,
                                               NSSearchFieldDelegate {
    static let shared = KeyboardShortcutsWindowController()

    private struct Row {
        let keys: String
        let action: String
        var isHeader: Bool { action.isEmpty }
    }

    private let table = NSTableView()
    private let search = NSSearchField()
    private var all: [Row] = []
    private var rows: [Row] = []

    // MARK: Keys that are not in a menu

    private static let contextual: [(String, [(String, String)])] = [
        ("Tree (navigator)", [
            ("↑  ↓", "previous / next document"),
            ("←  →", "collapse / expand"),
            ("↩", "edit the selected document"),
            ("⌘↑  ⌘↓", "move the document up / down"),
            ("⌘←  ⌘→", "move it out / in one level"),
            ("⌘C  ⌘V", "copy / paste the document"),
            ("⌘⌫", "delete the document (asks first)"),
            ("Esc", "in the search field: clear the search"),
        ]),
        ("Document (editor)", [
            ("Esc", "back to the tree"),
            ("⇥  ⇧⇥", "indent / outdent a list item"),
            ("↩", "at the end of a list item: next item"),
            ("⌘ click", "open a link on the line with the cursor"),
        ]),
        ("Mind map", [
            ("↑ ↓ ← →", "move the selection"),
            ("⌘ + arrows", "reorder, or move in / out one level"),
            ("⌥⌘ + arrows", "put a main branch on that side of the centre"),
            ("⇥", "new child node"),
            ("↩", "edit the document"),
            ("Space", "fold / unfold"),
            ("F2", "rename"),
            ("⌘⌫", "delete the node (asks first)"),
            ("Esc", "in the document panel: back to the map"),
        ]),
        ("Mouse", [
            ("double click", "tree: rename the document"),
            ("⇧ double click", "tree: mind map with that document in the centre"),
            ("drag", "tree: move the document; out of the window: hand over its file"),
            ("click", "document: open a link"),
            ("double click", "mind map: open the document"),
            ("drag", "mind map: onto a node = child, its edge = before / after, free space = that side"),
        ]),
    ]

    // MARK: Window

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 640),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Keyboard Shortcuts"
        window.minSize = NSSize(width: 420, height: 300)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("OutlinerKeyboardShortcuts")
        super.init(window: window)

        search.placeholderString = "Search shortcuts"
        search.delegate = self
        search.sendsSearchStringImmediately = true
        search.target = self
        search.action = #selector(filter(_:))

        let keys = NSTableColumn(identifier: .init("keys"))
        keys.width = 150
        keys.minWidth = 110
        let action = NSTableColumn(identifier: .init("action"))
        action.resizingMask = .autoresizingMask
        table.addTableColumn(keys)
        table.addTableColumn(action)
        table.headerView = nil
        table.style = .inset
        table.rowSizeStyle = .default
        table.usesAutomaticRowHeights = true
        table.selectionHighlightStyle = .none
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder

        let content = NSView()
        for v in [search, scroll] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            search.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            search.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        window.contentView = content
        window.center()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func showWindow(_ sender: Any?) {
        all = Self.contextualRows() + Self.menuRows()
        applyFilter()
        super.showWindow(sender)
        window?.makeFirstResponder(search)
    }

    // MARK: Rows

    private static func contextualRows() -> [Row] {
        contextual.flatMap { title, keys in [Row(keys: title, action: "")] + keys.map { Row(keys: $0.0, action: $0.1) } }
    }

    /// Every main-menu item with a key equivalent, grouped by menu ("Format", "Format › Find" …).
    private static func menuRows() -> [Row] {
        guard let main = NSApp.mainMenu else { return [] }
        var result: [Row] = []
        func walk(_ menu: NSMenu, path: String) {
            var section: [Row] = []
            for item in menu.items where !item.isSeparatorItem && !item.isHidden {
                if let sub = item.submenu, sub !== NSApp.servicesMenu {
                    continue
                }
                guard !item.keyEquivalent.isEmpty else { continue }
                let title = item.title.components(separatedBy: "   (").first ?? item.title
                section.append(Row(keys: glyphs(for: item), action: title))
            }
            if !section.isEmpty { result.append(Row(keys: "Menu: " + path, action: "")); result += section }
            for item in menu.items {
                if let sub = item.submenu, sub !== NSApp.servicesMenu {
                    walk(sub, path: path.isEmpty ? item.title : path + " › " + item.title)
                }
            }
        }
        for top in main.items {
            guard let sub = top.submenu else { continue }
            walk(sub, path: top.title)
        }
        return result
    }

    /// "⌃⌥⇧⌘K" in the order macOS shows modifiers.
    static func glyphs(for item: NSMenuItem) -> String {
        var key = item.keyEquivalent
        var mods = item.keyEquivalentModifierMask
        // An upper-case letter as key equivalent implies Shift.
        if key.count == 1, let c = key.unicodeScalars.first, CharacterSet.uppercaseLetters.contains(c) { mods.insert(.shift) }
        var s = ""
        if mods.contains(.control) { s += "⌃" }
        if mods.contains(.option) { s += "⌥" }
        if mods.contains(.shift) { s += "⇧" }
        if mods.contains(.command) { s += "⌘" }
        let special: [String: String] = [
            "\t": "⇥", "\r": "↩", " ": "Space", "\u{1b}": "Esc", "\u{8}": "⌫", "\u{7f}": "⌫",
            String(Character(UnicodeScalar(NSUpArrowFunctionKey)!)): "↑",
            String(Character(UnicodeScalar(NSDownArrowFunctionKey)!)): "↓",
            String(Character(UnicodeScalar(NSLeftArrowFunctionKey)!)): "←",
            String(Character(UnicodeScalar(NSRightArrowFunctionKey)!)): "→",
        ]
        key = special[key] ?? key.uppercased()
        return s + key
    }

    // MARK: Search

    @objc private func filter(_ sender: Any?) { applyFilter() }

    func controlTextDidChange(_ obj: Notification) { applyFilter() }

    private func applyFilter() {
        let words = search.stringValue.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        if words.isEmpty {
            rows = all
        } else {
            // Keep the matching rows and the header of their section.
            rows = []
            var header: Row?
            for row in all {
                if row.isHeader { header = row; continue }
                let text = (row.keys + " " + row.action + " " + (header?.keys ?? "")).lowercased()
                guard words.allSatisfy({ text.contains($0) }) else { continue }
                if let h = header { rows.append(h); header = nil }
                rows.append(row)
            }
        }
        table.reloadData()
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { rows[row].isHeader }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let r = rows[row]
        let label = NSTextField(wrappingLabelWithString: "")
        label.isSelectable = false
        if r.isHeader {
            label.stringValue = r.keys
            label.font = .systemFont(ofSize: 13, weight: .semibold)
            label.textColor = .secondaryLabelColor
        } else if tableColumn?.identifier.rawValue == "keys" {
            label.stringValue = r.keys
            label.font = .systemFont(ofSize: 13, weight: .medium)
            label.alignment = .right
        } else {
            label.stringValue = r.action
            label.font = .systemFont(ofSize: 13)
        }
        let cell = NSTableCellView()
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        cell.textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
            label.topAnchor.constraint(equalTo: cell.topAnchor, constant: r.isHeader ? 8 : 3),
            label.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -3),
        ])
        return cell
    }
}
