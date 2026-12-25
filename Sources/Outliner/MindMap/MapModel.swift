import Foundation

/// The outline seen through the layout of the mind maps. All changes, including the order of
/// siblings, go to the documents, so the navigator and every map show the same order.
final class MapModel {
    let store: DocumentStore
    let layout: MapLayout
    var root: OutlineNode { store.root }

    init(store: DocumentStore, layout: MapLayout) {
        self.store = store
        self.layout = layout
        layout.reconcile(with: root)
    }

    /// Is the node (still) part of the outline?
    func contains(_ node: OutlineNode) -> Bool { root.node(at: node.pathComponents) === node }

    func children(of node: OutlineNode) -> [OutlineNode] { layout.children(of: node) }

    func mapIndex(of node: OutlineNode) -> Int? {
        node.parent.flatMap { children(of: $0).firstIndex { $0 === node } }
    }

    private func added(_ node: OutlineNode, in parent: OutlineNode) -> OutlineNode {
        layout.setExpanded(true, parent)
        layout.reconcile(with: root)
        return node
    }

    func create(in parent: OutlineNode, at index: Int) throws -> OutlineNode {
        added(try store.createDocument(in: parent, at: index), in: parent)
    }

    func create(fromText text: String, in parent: OutlineNode, at index: Int) throws -> OutlineNode {
        added(try store.createDocument(fromText: text, in: parent, at: index), in: parent)
    }

    func copy(from url: URL, to parent: OutlineNode, at index: Int) throws -> OutlineNode {
        added(try store.copyDocument(from: url, to: parent, at: index), in: parent)
    }

    func rename(_ node: OutlineNode, to title: String) throws {
        let old = node.pathKey
        try store.rename(node, to: title, uniquify: false)
        store.syncTitleLine(of: node)
        layout.rekey(from: old, to: node.pathKey)
        layout.reconcile(with: root)
    }

    func delete(_ node: OutlineNode) throws {
        try store.delete(node)
        layout.reconcile(with: root)
    }

    /// `index` counts the siblings without the node itself. Reordering changes the navigator's order too.
    func move(_ node: OutlineNode, to parent: OutlineNode, at index: Int) throws {
        guard let oldParent = node.parent, parent !== node, !node.isAncestor(of: parent) else { return }
        let old = node.pathKey
        try store.move(node, to: parent, at: index)
        layout.rekey(from: old, to: node.pathKey)
        if parent !== oldParent { layout.setExpanded(true, parent) }
        layout.reconcile(with: root)
    }

    /// Where a main branch of `mapRoot` goes in the navigator's order to sit on `side` at `position`
    /// (counted clockwise within that side; nil = at the end of the side).
    func ringIndex(for node: OutlineNode, side: MapSide, position: Int?, mapRoot: OutlineNode) -> Int {
        layout.prepare(root: mapRoot)
        let others = children(of: mapRoot).filter { $0 !== node }
        let start = others.filter { layout.side(of: $0).ringRank < side.ringRank }.count
        let count = others.filter { layout.side(of: $0) == side }.count
        return start + min(max(0, position ?? count), count)
    }

    /// Siblings that lie next to the node in the map of `mapRoot`: for main branches only those on the same side.
    func neighbours(of node: OutlineNode, mapRoot: OutlineNode) -> [OutlineNode] {
        guard let parent = node.parent else { return [] }
        let siblings = children(of: parent)
        return parent === mapRoot ? siblings.filter { layout.side(of: $0) == layout.side(of: node) } : siblings
    }

    /// Where a move takes a node, by the navigator's rules
    /// (.up/.down = among its neighbours, .left/.right = out/in a level).
    func target(for node: OutlineNode, _ direction: MoveDirection, mapRoot: OutlineNode) -> (parent: OutlineNode, index: Int)? {
        guard node !== mapRoot, let parent = node.parent else { return nil }
        let near = neighbours(of: node, mapRoot: mapRoot)
        guard let index = near.firstIndex(where: { $0 === node }) else { return nil }
        let others = children(of: parent).filter { $0 !== node }
        func position(_ n: OutlineNode) -> Int { others.firstIndex { $0 === n } ?? 0 }
        switch direction {
        case .up: return index > 0 ? (parent, position(near[index - 1])) : nil
        case .down: return index < near.count - 1 ? (parent, position(near[index + 1]) + 1) : nil
        case .left:
            guard parent !== mapRoot, let grand = parent.parent, let i = mapIndex(of: parent) else { return nil }
            return (grand, i + 1)
        case .right: return index > 0 ? (near[index - 1], near[index - 1].children.count) : nil
        }
    }
}
