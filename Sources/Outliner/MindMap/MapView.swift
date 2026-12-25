import AppKit

protocol MapViewDelegate: AnyObject {
    func mapSelectionChanged(_ map: MapView)
    func map(_ map: MapView, open node: OutlineNode)
    /// ⌘+arrow, as seen on screen.
    func map(_ map: MapView, move arrow: MoveDirection)
    /// ⌥⌘+arrow: put a main branch on that side of the root.
    func map(_ map: MapView, place side: MapSide)
    func map(_ map: MapView, move node: OutlineNode, to parent: OutlineNode, at index: Int, side: MapSide?)
    func map(_ map: MapView, rename node: OutlineNode, to title: String) -> Bool
    func mapRequestsChild(_ map: MapView)
    func mapRequestsDelete(_ map: MapView)
    func mapLayoutChanged(_ map: MapView)
}

/// Draws the mind map (root in the centre, branches growing to all four sides) and handles mouse and keys.
final class MapView: NSView, NSTextFieldDelegate {
    final class Item {
        let node: OutlineNode
        let depth: Int
        let color: NSColor
        let side: MapSide
        weak var parent: Item?
        var children: [Item] = []
        var frame = NSRect.zero
        /// Space the subtree takes across its growing direction.
        var breadth: CGFloat = 0
        init(node: OutlineNode, depth: Int, color: NSColor, side: MapSide, parent: Item?) {
            self.node = node; self.depth = depth; self.color = color; self.side = side; self.parent = parent
        }
    }

    private enum Drop { case child(Item), before(Item), after(Item), side(MapSide) }

    weak var delegate: MapViewDelegate?
    private(set) var model: MapModel?
    /// The node in the centre; the whole outline or any document.
    private(set) var root: OutlineNode?
    private(set) var selected: OutlineNode?
    /// Visible nodes, depth-first.
    private(set) var items: [Item] = []
    private var byNode: [ObjectIdentifier: Item] = [:]

    private let padding: CGFloat = 60, foldRadius: CGFloat = 9
    private func levelGap(_ side: MapSide) -> CGFloat { side.isHorizontal ? 58 : 50 }
    private func siblingGap(_ side: MapSide) -> CGFloat { side.isHorizontal ? 12 : 18 }
    /// Half the height the left and right branches take.
    private var sideReach: CGFloat = 0
    private let maxTextWidth: CGFloat = 240

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return true }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return true }

    // MARK: - Layout

    private static let palette: [NSColor] = [.systemBlue, .systemOrange, .systemGreen, .systemPurple,
                                             .systemPink, .systemTeal, .systemBrown, .systemIndigo]

    private func font(_ depth: Int) -> NSFont {
        switch depth {
        case 0: return .systemFont(ofSize: 18, weight: .bold)
        case 1: return .systemFont(ofSize: 14, weight: .semibold)
        default: return .systemFont(ofSize: 13)
        }
    }

    private func inset(_ depth: Int) -> NSSize {
        depth == 0 ? NSSize(width: 20, height: 13) : NSSize(width: 12, height: depth == 1 ? 8 : 5)
    }

    private func text(_ title: String, depth: Int, color: NSColor) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        return NSAttributedString(string: title, attributes: [.font: font(depth), .foregroundColor: color, .paragraphStyle: style])
    }

    func item(for node: OutlineNode?) -> Item? { node.flatMap { byNode[ObjectIdentifier($0)] } }

    /// Shows the map of `root`; everything else starts over.
    func show(_ model: MapModel, root: OutlineNode, selecting node: OutlineNode? = nil) {
        self.model = model
        self.root = root
        selected = nil
        relayout()
        select(node ?? root, scroll: false, notify: false)
    }

    private func breadth(_ items: [Item], _ side: MapSide) -> CGFloat {
        items.reduce(0) { $0 + $1.breadth } + siblingGap(side) * CGFloat(max(0, items.count - 1))
    }

    /// Recomputes all positions. `anchor` (default: the selection) keeps its place on screen.
    func relayout(anchor: OutlineNode? = nil) {
        guard let model, let rootNode = root else { items = []; byNode = [:]; needsDisplay = true; return }
        let anchorNode = anchor ?? selected
        let oldFrame = item(for: anchorNode)?.frame
        items = []
        byNode = [:]
        model.layout.prepare(root: rootNode)

        func build(_ node: OutlineNode, depth: Int, color: NSColor, side: MapSide, parent: Item?) -> Item {
            let item = Item(node: node, depth: depth, color: color, side: side, parent: parent)
            items.append(item)
            byNode[ObjectIdentifier(node)] = item
            let title = text(node.title, depth: depth, color: .labelColor)
            let size = title.boundingRect(with: NSSize(width: maxTextWidth, height: 200), options: [.usesLineFragmentOrigin]).size
            let pad = inset(depth)
            item.frame.size = NSSize(width: max(44, ceil(size.width) + 2 * pad.width + 2), height: ceil(size.height) + 2 * pad.height)
            if depth == 0 {
                item.children = model.children(of: node).map {
                    build($0, depth: 1, color: Self.palette[model.layout.color(of: $0) % Self.palette.count],
                          side: model.layout.side(of: $0), parent: item)
                }
            } else if model.layout.isExpanded(node) {
                item.children = model.children(of: node).map { build($0, depth: depth + 1, color: color, side: side, parent: item) }
            }
            item.breadth = max(side.isHorizontal ? item.frame.height : item.frame.width, breadth(item.children, side))
            return item
        }
        /// `level`: where the item starts in growing direction; `cross`: start of its space across it.
        func place(_ item: Item, level: CGFloat, cross: CGFloat) {
            let size = item.frame.size, side = item.side
            let middle = cross + item.breadth / 2
            let next: CGFloat
            switch side {
            case .right: item.frame.origin = NSPoint(x: level, y: middle - size.height / 2); next = item.frame.maxX + levelGap(side)
            case .left: item.frame.origin = NSPoint(x: level - size.width, y: middle - size.height / 2); next = item.frame.minX - levelGap(side)
            case .top: item.frame.origin = NSPoint(x: middle - size.width / 2, y: level - size.height); next = item.frame.minY - levelGap(side)
            case .bottom: item.frame.origin = NSPoint(x: middle - size.width / 2, y: level); next = item.frame.maxY + levelGap(side)
            }
            placeAll(item.children, side, level: next, cross: middle - breadth(item.children, side) / 2)
        }
        func placeAll(_ list: [Item], _ side: MapSide, level: CGFloat, cross: CGFloat) {
            var cross = cross
            for item in list { place(item, level: level, cross: cross); cross += item.breadth + siblingGap(side) }
        }

        // The root is at (0, 0) first.
        let root = build(rootNode, depth: 0, color: .controlAccentColor, side: .right, parent: nil)
        let half = NSSize(width: root.frame.width / 2, height: root.frame.height / 2)
        root.frame.origin = NSPoint(x: -half.width, y: -half.height)
        let groups = Dictionary(grouping: root.children, by: \.side)
        sideReach = max(breadth(groups[.right] ?? [], .right), breadth(groups[.left] ?? [], .left)) / 2
        for (side, list) in groups {
            let across = breadth(list, side)
            let level: CGFloat
            if side.isHorizontal {
                level = half.width + levelGap(side)
            } else {
                // Wide rows above and below keep clear of the branches at the sides.
                let isWide = across / 2 > half.width + levelGap(.right) / 2
                level = (isWide ? max(half.height, sideReach) : half.height) + levelGap(side)
            }
            // Clockwise from the top right: left and bottom are filled against the reading direction.
            placeAll(side.isRingReversed ? list.reversed() : list, side,
                     level: side == .right || side == .bottom ? level : -level, cross: -across / 2)
        }

        // The canvas is symmetric, so the root is always in its centre.
        let visible = enclosingScrollView?.contentView.bounds.size ?? .zero
        let bounds = items.reduce(NSRect.zero) { $0.union($1.frame) }
        let width = max(2 * (max(-bounds.minX, bounds.maxX) + padding), visible.width)
        let height = max(2 * (max(-bounds.minY, bounds.maxY) + padding), visible.height)
        for item in items {
            item.frame.origin = NSPoint(x: (item.frame.minX + width / 2).rounded(), y: (item.frame.minY + height / 2).rounded())
        }
        setFrameSize(NSSize(width: width, height: height))

        if let oldFrame, let new = item(for: anchorNode)?.frame, let clip = enclosingScrollView?.contentView {
            scrollClip(clip, to: NSPoint(x: clip.bounds.minX + new.midX - oldFrame.midX, y: clip.bounds.minY + new.midY - oldFrame.midY))
        }
        if let editingNode, let item = item(for: editingNode) { editor?.frame = editorFrame(item) }
        needsDisplay = true
    }

    private func scrollClip(_ clip: NSClipView, to origin: NSPoint) {
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin)
        enclosingScrollView?.reflectScrolledClipView(clip)
    }

    func centerRoot() {
        guard let clip = enclosingScrollView?.contentView else { return }
        scrollClip(clip, to: NSPoint(x: bounds.midX - clip.bounds.width / 2, y: bounds.midY - clip.bounds.height / 2))
    }

    // MARK: - Selection

    /// Selects a node, unfolding its ancestors if needed.
    func select(_ node: OutlineNode?, scroll: Bool = true, notify: Bool = true) {
        let changed = node !== selected
        selected = node
        if let node, item(for: node) == nil, let model {
            guard root?.isAncestor(of: node) == true else { select(root, scroll: scroll, notify: notify); return }
            var p = node.parent
            while let cur = p, cur !== root { model.layout.setExpanded(true, cur); p = cur.parent }
            relayout()
        }
        needsDisplay = true
        if scroll { scrollToSelection() }
        if changed && notify { delegate?.mapSelectionChanged(self) }
    }

    func scrollToSelection() {
        if let frame = item(for: selected)?.frame { scrollToVisible(frame.insetBy(dx: -40, dy: -30)) }
    }

    func setExpanded(_ expanded: Bool, _ node: OutlineNode) {
        guard let model, node !== root, !node.children.isEmpty, model.layout.isExpanded(node) != expanded else { return }
        model.layout.setExpanded(expanded, node)
        // Never leave the selection inside a folded branch.
        if !expanded, let selected, node.isAncestor(of: selected) { select(node, scroll: false) }
        relayout(anchor: node)
        delegate?.mapLayoutChanged(self)
    }

    private func isExpanded(_ node: OutlineNode) -> Bool { node === root || model?.layout.isExpanded(node) == true && !node.children.isEmpty }

    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let arrow: MoveDirection?
        switch event.specialKey {
        case .upArrow?: arrow = .up
        case .downArrow?: arrow = .down
        case .leftArrow?: arrow = .left
        case .rightArrow?: arrow = .right
        default: arrow = nil
        }
        if let arrow, mods == .command { delegate?.map(self, move: arrow); return }
        if let arrow, mods == [.command, .option] { delegate?.map(self, place: Self.side(arrow)); return }
        if let arrow, mods.isEmpty { step(arrow); return }
        if mods == .command, event.keyCode == 51 { delegate?.mapRequestsDelete(self); return } // ⌘⌫
        guard mods.isEmpty else { super.keyDown(with: event); return }
        switch event.keyCode {
        case 36, 76: if let selected { delegate?.map(self, open: selected) }   // Return, Enter
        case 48: delegate?.mapRequestsChild(self)                              // Tab
        case 49: if let selected { setExpanded(!isExpanded(selected), selected) } // Space
        case 120: beginRenaming()                                              // F2
        default: super.keyDown(with: event)
        }
    }

    static func side(_ arrow: MoveDirection) -> MapSide {
        switch arrow { case .up: return .top; case .down: return .bottom; case .left: return .left; case .right: return .right }
    }

    /// Plain arrows move the selection as seen on screen: along the level, away from the root
    /// (unfolds first) or towards it (folds first).
    private func step(_ arrow: MoveDirection) {
        guard let current = item(for: selected) else { select(root); return }
        guard current.depth > 0 else {
            let list = current.children.filter { $0.side == Self.side(arrow) }
            if !list.isEmpty { select(list[(list.count - 1) / 2].node) }
            return
        }
        switch current.side.meaning(of: arrow) {
        case .right:
            if !isExpanded(current.node) { setExpanded(true, current.node) } else if let c = current.children.first { select(c.node) }
        case .left:
            if isExpanded(current.node) { setExpanded(false, current.node) } else if let p = current.parent { select(p.node) }
        case let along:
            // As seen on screen (main branches on the left and at the bottom run against the list order).
            let level = items.filter { $0.depth == current.depth && $0.side == current.side }
                .sorted { current.side.isHorizontal ? $0.frame.midY < $1.frame.midY : $0.frame.midX < $1.frame.midX }
            guard let i = level.firstIndex(where: { $0 === current }) else { return }
            let next = along == .up ? i - 1 : i + 1
            if level.indices.contains(next) { select(level[next].node) }
        }
    }

    // MARK: - Mouse

    private var pressed: Item?
    private var pressPoint = NSPoint.zero
    private var dragPoint: NSPoint?
    private var drop: Drop?
    var isBusy: Bool { editor != nil || dragPoint != nil }

    private func foldRect(_ item: Item) -> NSRect? {
        guard item.depth > 0, !item.node.children.isEmpty else { return nil }
        let f = item.frame, d = foldRadius + 3
        let center: NSPoint
        switch item.side {
        case .right: center = NSPoint(x: f.maxX + d, y: f.midY)
        case .left: center = NSPoint(x: f.minX - d, y: f.midY)
        case .top: center = NSPoint(x: f.midX, y: f.minY - d)
        case .bottom: center = NSPoint(x: f.midX, y: f.maxY + d)
        }
        return NSRect(x: center.x - foldRadius, y: center.y - foldRadius, width: 2 * foldRadius, height: 2 * foldRadius)
    }

    private func hit(_ point: NSPoint) -> Item? { items.first { $0.frame.contains(point) } }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        endEditing(commit: true)
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        if let item = items.first(where: { foldRect($0)?.insetBy(dx: -3, dy: -3).contains(point) == true }) {
            setExpanded(!isExpanded(item.node), item.node)
            return
        }
        guard let item = hit(point) else { return }
        if event.clickCount == 2 {
            pressed = nil
            delegate?.map(self, open: item.node)
            return
        }
        select(item.node, scroll: false)
        pressed = item.depth == 0 ? nil : item
        pressPoint = point
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressed else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard dragPoint != nil || hypot(point.x - pressPoint.x, point.y - pressPoint.y) > 5 else { return }
        autoscroll(with: event)
        dragPoint = point
        drop = dropTarget(at: point, for: pressed.node)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil; dragPoint = nil; drop = nil; needsDisplay = true }
        guard let node = pressed?.node, dragPoint != nil, let drop, let model, let root else { return }
        dragPoint = nil
        switch drop {
        case .child(let item):
            delegate?.map(self, move: node, to: item.node, at: item.node.children.count, side: nil)
        case .before(let item), .after(let item):
            guard let parent = item.node.parent,
                  var i = model.children(of: parent).filter({ $0 !== node }).firstIndex(where: { $0 === item.node }) else { return }
            // Before/after on screen; main branches on the left and at the bottom run the other way in the order.
            var after = false
            if case .after = drop { after = true }
            if item.depth == 1, item.side.isRingReversed { after.toggle() }
            if after { i += 1 }
            delegate?.map(self, move: node, to: parent, at: i, side: item.depth == 1 ? item.side : nil)
        case .side(let side):
            // Between the branches already there, according to the position.
            let point = convert(event.locationInWindow, from: nil)
            let there = model.children(of: root).filter { $0 !== node && model.layout.side(of: $0) == side }
            let before = there.filter { n in
                guard let f = self.item(for: n)?.frame else { return false }
                return side.isHorizontal ? f.midY < point.y : f.midX < point.x
            }.count
            let position = side.isRingReversed ? there.count - before : before
            let index = model.ringIndex(for: node, side: side, position: position, mapRoot: root)
            delegate?.map(self, move: node, to: root, at: index, side: side)
        }
    }

    /// Middle of a node: becomes its child. Its edges: goes before / after it. The root, or for a
    /// main branch any free space: goes to that side of the root.
    private func dropTarget(at point: NSPoint, for node: OutlineNode) -> Drop? {
        let target = items.first {
            let gap = siblingGap($0.side) / 2
            return $0.frame.insetBy(dx: $0.side.isHorizontal ? -6 : -gap, dy: $0.side.isHorizontal ? -gap : -6).contains(point)
        }
        guard let item = target else { return node.parent === root ? .side(side(at: point)) : nil }
        if item.depth == 0 { return .side(side(at: point)) }
        guard item.node !== node, !node.isAncestor(of: item.node) else { return nil }
        let f = item.frame
        let position = item.side.isHorizontal ? (point.y - f.minY) / f.height : (point.x - f.minX) / f.width
        return position < 0.25 ? .before(item) : position > 0.75 ? .after(item) : .child(item)
    }

    /// The side of the root a point belongs to.
    private func side(at point: NSPoint) -> MapSide {
        guard let f = items.first?.frame else { return .right }
        let dx = point.x - f.midX, dy = point.y - f.midY
        let horizontal: Bool
        if f.contains(point) {
            horizontal = abs(dx) / f.width > abs(dy) / f.height
        } else {
            let outX = abs(dx) - f.width / 2, outY = abs(dy) - f.height / 2
            // Beside the root, the height of the left and right branches counts as their area.
            horizontal = outX > outY || (outX > 0 && abs(dy) < sideReach)
        }
        return horizontal ? (dx > 0 ? .right : .left) : (dy > 0 ? .bottom : .top)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        endEditing(commit: true)
        guard let item = hit(convert(event.locationInWindow, from: nil)) else { return nil }
        window?.makeFirstResponder(self)
        select(item.node, scroll: false)
        return menu
    }

    // MARK: - Editing the title in place

    private var editor: NSTextField?
    private var editingNode: OutlineNode?

    private func editorFrame(_ item: Item) -> NSRect {
        let height = ceil(font(item.depth).boundingRectForFont.height) + 8
        return NSRect(x: item.frame.minX, y: item.frame.midY - height / 2, width: max(200, item.frame.width + 20), height: height)
    }

    func beginRenaming() {
        endEditing(commit: true)
        guard let node = selected, !node.isRoot, let item = item(for: node) else { NSSound.beep(); return }
        scrollToSelection()
        let field = NSTextField(string: node.title)
        field.font = font(item.depth)
        field.isBordered = true
        field.bezelStyle = .roundedBezel
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = self
        field.frame = editorFrame(item)
        addSubview(field)
        window?.makeFirstResponder(field)   // also selects the title
        // Set last: taking the focus may end a previous editing session.
        editor = field
        editingNode = node
    }

    /// Returns false if the new title was refused.
    @discardableResult
    func endEditing(commit: Bool) -> Bool {
        guard let field = editor, let node = editingNode else { return true }
        let title = field.stringValue
        let hadFocus = field.currentEditor() != nil
        editor = nil          // first: removing the field ends editing again
        editingNode = nil
        field.delegate = nil
        field.removeFromSuperview()
        if hadFocus { window?.makeFirstResponder(self) }
        guard commit, title != node.title, !title.trimmingCharacters(in: .whitespaces).isEmpty else { return true }
        return delegate?.map(self, rename: node, to: title) ?? false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if obj.object as? NSTextField === editor { endEditing(commit: true) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): endEditing(commit: true)
        case #selector(NSResponder.insertTab(_:)): if endEditing(commit: true) { delegate?.mapRequestsChild(self) }
        case #selector(NSResponder.cancelOperation(_:)): endEditing(commit: false)
        default: return false
        }
        return true
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        for item in items {
            for child in item.children { drawLink(item, child, dirtyRect) }
        }
        for item in items where item.frame.insetBy(dx: -30, dy: -30).intersects(dirtyRect) { drawNode(item) }
        drawDrag()
    }

    private func drawLink(_ from: Item, _ to: Item, _ dirtyRect: NSRect) {
        let end: NSPoint
        switch to.side {
        case .right: end = NSPoint(x: to.frame.minX, y: to.frame.midY)
        case .left: end = NSPoint(x: to.frame.maxX, y: to.frame.midY)
        case .top: end = NSPoint(x: to.frame.midX, y: to.frame.maxY)
        case .bottom: end = NSPoint(x: to.frame.midX, y: to.frame.minY)
        }
        strokeLink(from, to: end, side: to.side, color: to.color, width: to.depth == 1 ? 2.5 : 1.5, dirtyRect)
    }

    private func strokeLink(_ from: Item, to end: NSPoint, side: MapSide, color: NSColor, width: CGFloat, _ dirtyRect: NSRect) {
        // Starts at the fold button, or at the edge of the root.
        let f = foldRect(from) ?? from.frame
        let start: NSPoint
        switch side {
        case .right: start = NSPoint(x: f.maxX, y: f.midY)
        case .left: start = NSPoint(x: f.minX, y: f.midY)
        case .top: start = NSPoint(x: f.midX, y: f.minY)
        case .bottom: start = NSPoint(x: f.midX, y: f.maxY)
        }
        let box = NSRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
        guard box.insetBy(dx: -3, dy: -3).intersects(dirtyRect) else { return }
        let mid = NSPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        let path = NSBezierPath()
        path.move(to: start)
        path.curve(to: end, controlPoint1: side.isHorizontal ? NSPoint(x: mid.x, y: start.y) : NSPoint(x: start.x, y: mid.y),
                   controlPoint2: side.isHorizontal ? NSPoint(x: mid.x, y: end.y) : NSPoint(x: end.x, y: mid.y))
        path.lineWidth = width
        color.withAlphaComponent(0.65).setStroke()
        path.stroke()
    }

    private func drawNode(_ item: Item) {
        let radius = item.depth == 0 ? item.frame.height / 2 : 8
        let path = NSBezierPath(roundedRect: item.frame, xRadius: radius, yRadius: radius)
        NSColor.textBackgroundColor.setFill()
        path.fill()
        var ink = NSColor.labelColor
        switch item.depth {
        case 0: Theme.navy.setFill(); ink = .white
        case 1: item.color.withAlphaComponent(0.28).setFill()
        default: item.color.withAlphaComponent(0.08).setFill()
        }
        path.fill()
        path.lineWidth = 1
        item.color.withAlphaComponent(0.55).setStroke()
        if item.depth > 0 { path.stroke() }

        if item.node === selected {
            let focused = window?.firstResponder === self
            let ring = NSBezierPath(roundedRect: item.frame.insetBy(dx: -3, dy: -3), xRadius: radius + 3, yRadius: radius + 3)
            ring.lineWidth = 3
            (focused ? NSColor.controlAccentColor : NSColor.tertiaryLabelColor).setStroke()
            ring.stroke()
        }
        let pad = inset(item.depth)
        text(item.node.title, depth: item.depth, color: ink)
            .draw(with: item.frame.insetBy(dx: pad.width, dy: pad.height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])

        // Fold button: "–" when open, the number of children when folded.
        if let rect = foldRect(item) {
            let open = isExpanded(item.node)
            let circle = NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1))
            (open ? NSColor.textBackgroundColor : item.color).setFill()
            circle.fill()
            item.color.setStroke()
            circle.stroke()
            let label = NSAttributedString(string: open ? "–" : "\(item.node.children.count)", attributes: [
                .font: NSFont.systemFont(ofSize: item.node.children.count > 99 && !open ? 7.5 : 9.5, weight: .bold),
                .foregroundColor: open ? item.color : NSColor.white,
            ])
            let size = label.size()
            label.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
        }
    }

    private func drawDrag() {
        guard let pressed, let dragPoint else { return }
        NSColor.controlAccentColor.setStroke()
        NSColor.controlAccentColor.setFill()
        switch drop {
        case .child(let item)?:
            let path = NSBezierPath(roundedRect: item.frame.insetBy(dx: -4, dy: -4), xRadius: 11, yRadius: 11)
            path.lineWidth = 3
            path.stroke()
        case .before(let item)?, .after(let item)?:
            var isAfter = false
            if case .after? = drop { isAfter = true }
            let f = item.frame, gap = siblingGap(item.side) / 2
            if item.side.isHorizontal {
                NSRect(x: f.minX, y: (isAfter ? f.maxY + gap : f.minY - gap) - 1.5, width: f.width, height: 3).fill()
            } else {
                NSRect(x: (isAfter ? f.maxX + gap : f.minX - gap) - 1.5, y: f.minY, width: 3, height: f.height).fill()
            }
        case .side(let side)?:
            // Shows the branch where it would grow.
            if let root = items.first { strokeLink(root, to: dragPoint, side: side, color: pressed.color, width: 4, .infinite) }
        case nil: break
        }
        let ghost = NSRect(x: dragPoint.x + 10, y: dragPoint.y + 8, width: pressed.frame.width, height: pressed.frame.height)
        pressed.color.withAlphaComponent(0.35).setFill()
        NSBezierPath(roundedRect: ghost, xRadius: 8, yRadius: 8).fill()
        let pad = inset(pressed.depth)
        text(pressed.node.title, depth: pressed.depth, color: .labelColor)
            .draw(with: ghost.insetBy(dx: pad.width, dy: pad.height), options: [.usesLineFragmentOrigin])
    }
}
