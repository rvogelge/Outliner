import AppKit

/// `Outliner --test-mind-map <empty folder>`: drives the real window with key and mouse events on a small
/// outline in that folder, and checks the files (run via scripts/test-mindmap.sh). Never touches the user's outline.
enum MapSelfTest {
    static func run(in dir: URL) -> Never {
        let fm = FileManager.default
        let root = dir.appendingPathComponent("outline"), layouts = dir.appendingPathComponent("layouts")
        guard !fm.fileExists(atPath: root.path) else { print("Folder is not empty"); exit(2) }
        UserDefaults.standard.setVolatileDomain(["RootFolderPath": root.path, "MindMapLayouts": layouts.path],
                                                forName: UserDefaults.argumentDomain)
        var failures = 0
        func check(_ what: String, _ ok: Bool) { print(ok ? "ok   \(what)" : "FAIL \(what)"); if !ok { failures += 1 } }
        func put(_ path: String) {
            let url = root.appendingPathComponent(path + ".md")
            try! fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try! "# \(url.deletingPathExtension().lastPathComponent)\n\ntext\n".write(to: url, atomically: true, encoding: .utf8)
        }
        func exists(_ path: String) -> Bool { fm.fileExists(atPath: root.appendingPathComponent(path).path) }
        for p in ["A", "A/A1", "A/A2", "B", "C", "C/C1"] { put(p) }
        let orderFile = root.appendingPathComponent(".outliner.json")
        try! #"{"order":["C","A","B"]}"#.write(to: orderFile, atomically: true, encoding: .utf8)
        func outliner() -> [String] {
            let json = try? JSONSerialization.jsonObject(with: Data(contentsOf: orderFile)) as? [String: [String]]
            return json?["order"] ?? []
        }

        // Layout of the former stand-alone app: must be taken over.
        let legacy = dir.appendingPathComponent("legacy"), rootPath = root.standardizedFileURL.path
        let name = MapLayout(rootURL: root, directory: legacy, legacy: legacy).url
        try! fm.createDirectory(at: legacy, withIntermediateDirectories: true)
        let old = """
        {"version":1,"root":"\(rootPath)","order":{"":["B","A","C"]},"expanded":["A"],"colors":{"A":3},"known":["A","B","C"],"selected":"A"}
        """
        try! old.write(to: name, atomically: true, encoding: .utf8)
        let migrated = MapLayout(rootURL: root, directory: dir.appendingPathComponent("none"), legacy: legacy)
        let plain = DocumentStore(rootURL: root)
        check("takes over the Mindmap app's layout (but not its order)",
              migrated.children(of: plain.root).map(\.title) == ["C", "A", "B"] && migrated.isExpanded(plain.root.node(at: ["A"])!)
              && migrated.color(of: plain.root.node(at: ["A"])!) == 3)

        let main = MainWindowController()
        main.window?.orderFront(nil)
        main.openFullMindMap(nil)
        var wc = main.mapWindows[0]
        var window: NSWindow { wc.window! }
        var map: MapView { wc.map }
        func side(_ path: String) -> MapSide? { map.item(for: node(path))?.side }
        func titles(_ n: OutlineNode? = nil) -> [String] { main.mapModel.children(of: n ?? main.store.root).map(\.title) }
        func node(_ path: String) -> OutlineNode? { main.store.root.node(at: path.split(separator: "/").map(String.init)) }
        func key(_ code: UInt16, _ chars: String = "", _ mods: NSEvent.ModifierFlags = []) {
            let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: window.windowNumber,
                                     context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
            window.sendEvent(e)
        }
        func arrow(_ k: NSEvent.SpecialKey, _ mods: NSEvent.ModifierFlags = []) {
            let codes: [NSEvent.SpecialKey: UInt16] = [.upArrow: 126, .downArrow: 125, .leftArrow: 123, .rightArrow: 124]
            key(codes[k]!, String(Character(k.unicodeScalar)), mods.union([.function, .numericPad]))
        }
        func mouse(_ type: NSEvent.EventType, _ p: NSPoint, clicks: Int = 1) {
            let e = NSEvent.mouseEvent(with: type, location: map.convert(p, to: nil), modifierFlags: [], timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
            switch type { case .leftMouseDown: map.mouseDown(with: e); case .leftMouseDragged: map.mouseDragged(with: e); default: map.mouseUp(with: e) }
        }
        func center(_ path: String) -> NSPoint { let f = map.item(for: node(path))!.frame; return NSPoint(x: f.midX, y: f.midY) }
        func click(_ path: String, clicks: Int = 1) { let p = center(path); mouse(.leftMouseDown, p, clicks: clicks); mouse(.leftMouseUp, p, clicks: clicks) }
        func type(_ s: String) { (window.firstResponder as? NSTextView)?.insertText(s, replacementRange: NSRange(location: NSNotFound, length: 0)) }
        func wait(_ s: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        func snapshot(_ name: String) {
            guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name))
        }

        func drag(_ path: String, to p: NSPoint) { mouse(.leftMouseDown, center(path)); mouse(.leftMouseDragged, p); mouse(.leftMouseUp, p) }
        func rootFrame() -> NSRect { map.items[0].frame }
        func noOverlap() -> Bool {
            for (i, a) in map.items.enumerated() { for b in map.items[(i + 1)...] where a.frame.intersects(b.frame) { return false } }
            return true
        }
        func rootIsCentred() -> Bool { abs(rootFrame().midX - map.bounds.midX) < 1 && abs(rootFrame().midY - map.bounds.midY) < 1 }

        // Navigator order C, A, B: the first half right, the rest left.
        check("starts with the navigator's order on both sides",
              titles() == ["C", "A", "B"] && side("C") == .right && side("A") == .right && side("B") == .left)
        check("the root is in the centre", rootIsCentred() && map.item(for: node("B"))!.frame.maxX < rootFrame().minX)
        click("A")
        check("click selects", map.selected === node("A"))
        arrow(.upArrow, .command)
        check("⌘↑ reorders map and navigator alike", titles() == ["A", "C", "B"] && outliner() == ["A", "C", "B"])
        arrow(.downArrow, .command)
        check("⌘↓ moves it back in both", titles() == ["C", "A", "B"] && outliner() == ["C", "A", "B"])
        main.navigator(main.navigator, moveNode: node("B")!, to: main.store.root, at: 0)
        check("reordering in the navigator reorders the map", titles() == ["B", "C", "A"] && side("B") == .right && side("A") == .left)
        main.navigator(main.navigator, moveNode: node("B")!, to: main.store.root, at: 2)
        check("…and the ring stays clockwise", titles() == ["C", "A", "B"] && side("C") == .right && side("A") == .right && side("B") == .left)
        click("A")
        arrow(.rightArrow, .command)
        check("⌘→ on the right moves into the previous sibling", exists("C/A/A1.md") && map.selected?.pathKey == "C/A")
        arrow(.leftArrow, .command)
        check("⌘← moves out again, on the same side", exists("A/A1.md") && titles() == ["C", "A", "B"] && side("A") == .right)
        arrow(.leftArrow, .command)
        check("⌘← towards the root changes the side, at the end of it", side("A") == .left && exists("A.md") && outliner() == ["C", "B", "A"])
        check("the left side runs clockwise: upwards", map.item(for: node("A"))!.frame.maxY < map.item(for: node("B"))!.frame.minY)
        arrow(.downArrow, .command)
        check("⌘↓ on the left moves down on screen, earlier in the navigator",
              outliner() == ["C", "A", "B"] && map.item(for: node("A"))!.frame.minY > map.item(for: node("B"))!.frame.maxY)
        arrow(.upArrow, .command)
        arrow(.leftArrow, .command)
        check("⌘← on the left moves into the previous sibling", exists("B/A.md") && side("B/A") == .left)
        arrow(.rightArrow, .command)
        check("⌘→ on the left moves out", exists("A.md") && side("A") == .left && titles() == ["C", "B", "A"])
        arrow(.upArrow, [.command, .option])
        check("⌥⌘↑ puts a branch on top", side("A") == .top && map.item(for: node("A"))!.frame.maxY < rootFrame().minY)
        drag("B", to: NSPoint(x: rootFrame().midX + 5, y: rootFrame().maxY + 150))
        check("dragging to free space below puts it at the bottom", side("B") == .bottom && map.item(for: node("B"))!.frame.minY > rootFrame().maxY)
        check("the navigator follows the ring: right, bottom, left, top", outliner() == ["C", "B", "A"])

        click("A"); map.setExpanded(true, node("A")!)
        check("top branches grow upwards", map.item(for: node("A/A1"))!.frame.maxY < map.item(for: node("A"))!.frame.minY)
        arrow(.upArrow)
        check("↑ goes to the child", map.selected === node("A/A1"))
        arrow(.rightArrow)
        check("→ goes to the next sibling", map.selected === node("A/A2"))
        arrow(.leftArrow, .command)
        check("⌘← reorders a row, in the navigator too", titles(node("A")) == ["A2", "A1"] && node("A")!.children.map(\.title) == ["A2", "A1"])
        arrow(.downArrow); arrow(.downArrow)
        check("↓ goes to the parent, then folds", map.selected === node("A") && map.item(for: node("A/A2")) == nil)
        arrow(.upArrow)

        click("A")
        key(48, "\t")
        check("Tab creates a child and edits its title", exists("A/Untitled.md") && window.firstResponder is NSTextView)
        type("Idea"); key(48, "\t"); type("Deep"); key(36, "\r")
        check("titles are kept; Tab while typing goes deeper", exists("A/Idea/Deep.md") && !exists("A/Untitled.md"))
        check("the main window's tree follows", main.store.root.node(at: ["A", "Idea", "Deep"]) != nil && main.navigator.outlineView.numberOfRows >= 3)

        click("C"); map.setExpanded(true, node("C")!)
        for i in 1...12 { click("C"); wc.newChildDocument(nil); type("Entry \(i)"); key(36, "\r") }
        for i in 1...4 { click("A"); wc.newChildDocument(nil); type("A longer title number \(i)"); key(36, "\r") }
        check("nothing overlaps, the root stays centred", noOverlap() && rootIsCentred())
        wc.fitMap(nil); wait(0.2); snapshot("four-sides.png"); wc.actualMapSize(nil)

        // One place for editing at a time.
        main.navigator.select(node("A/A1"), notify: true)
        click("A/A1"); click("A/A1", clicks: 2)
        check("double click opens the document", wc.editor.editableNode === node("A/A1") && window.firstResponder === wc.editor.textView)
        check("the main window shows a note meanwhile", main.editor.node === node("A/A1") && main.editor.editableNode == nil)
        wait(0.3); snapshot("document.png")
        wc.editor.textView.setSelectedRange(NSRange(location: 0, length: 4))
        type("# Renamed")
        key(53, "\u{1b}")
        check("editing the title line renames the node, Esc returns", exists("A/Renamed.md") && titles(node("A")).prefix(2) == ["A2", "Renamed"]
              && window.firstResponder === map)
        wc.toggleDocument(nil)
        check("closing the document gives it back to the main window", main.editor.editableNode === node("A/Renamed"))

        // A map of one document.
        let full = wc
        main.navigator.select(node("A"), notify: true)
        main.window?.makeFirstResponder(main.navigator.outlineView)
        let menuItem = main.navigator.outlineView.menu?.items.first { $0.title == "Open as Mind Map" }
        let handled = menuItem?.action.map { main.window!.firstResponder!.tryToPerform($0, with: menuItem) } ?? false
        check("the navigator's context menu opens a mind map window", handled && main.mapWindows.count == 2 && main.mapWindows.last?.window !== main.window)
        wc = main.mapWindows.last!
        check("a selected document becomes the root", wc !== full && map.items[0].node === node("A") && rootIsCentred()
              && map.items.allSatisfy { $0.node === node("A") || node("A")!.isAncestor(of: $0.node) })
        click("A/Idea")
        arrow(.downArrow, [.command, .option])
        check("its branches have sides of their own", side("A/Idea") == .bottom && full.map.item(for: node("A/Idea"))?.side == .top)
        click("A")
        let before = node("A")!.children.count
        key(48, "\t"); type("Sub"); key(36, "\r")
        check("Tab on the root adds a main branch, shown in both maps",
              node("A")!.children.count == before + 1 && full.map.item(for: node("A/Sub")) != nil)
        wait(0.2); snapshot("sub-root.png")
        check("renaming in the main window updates the map", main.navigator(main.navigator, rename: node("A")!, to: "Z")
              && window.title.hasSuffix("Z") && node("Z/Idea") != nil && side("Z/Idea") == .bottom)

        // Changes in Finder.
        wait(2)
        try! fm.moveItem(at: root.appendingPathComponent("Z"), to: root.appendingPathComponent("Y"))
        try! fm.moveItem(at: root.appendingPathComponent("Z.md"), to: root.appendingPathComponent("Y.md"))
        wait(3)
        check("the full map follows an outside rename, keeping order and side",
              full.map.item(for: node("Y"))?.side == .top && titles(node("Y")).prefix(2) == ["A2", "Renamed"])
        check("no layout data in the outline folder",
              (fm.enumerator(atPath: root.path)?.allObjects as? [String])?.allSatisfy { $0.hasSuffix(".md") || $0.hasSuffix(".outliner.json") || !$0.contains(".") } == true)

        wc = full
        main.saveAllEditors()
        let again = MapModel(store: DocumentStore(rootURL: root), layout: MapLayout(rootURL: root))
        check("order and sides survive a restart", again.children(of: again.root).map(\.title) == titles()
              && again.layout.side(of: again.root.node(at: ["B"])!) == .bottom)
        print(failures == 0 ? "All passed" : "\(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
