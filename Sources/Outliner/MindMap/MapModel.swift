import Foundation

/// The outline seen through the layout of the mind maps. Hierarchy changes go to the documents;
/// reordering siblings only changes the layout.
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

    /// Adds a node to `parent` through `add` (which gets the index in the navigator's order) so that it
    /// appears at `index` in the map.
    private func place(in parent: OutlineNode, at index: Int, _ add: (Int) throws -> OutlineNode) throws -> OutlineNode {
        let siblings = children(of: parent)
        let i = max(0, min(index, siblings.count))
        let storeIndex = i == siblings.count ? siblings.count : i == 0 ? 0 : siblings[i - 1].indexInParent! + 1
        var titles = siblings.map(\.title)
        let ownOrder = layout.hasOwnOrder(parent)
        let node = try add(storeIndex)
        titles.insert(node.title, at: i)
        if ownOrder { layout.setOrder(titles, of: parent) }
        layout.setExpanded(true, parent)
        layout.reconcile(with: root)
        return node
    }

    func create(in parent: OutlineNode, at index: Int) throws -> OutlineNode {
        try place(in: parent, at: index) { try store.createDocument(in: parent, at: $0) }
    }

    func create(fromText text: String, in parent: OutlineNode, at index: Int) throws -> OutlineNode {
        try place(in: parent, at: index) { try store.createDocument(fromText: text, in: parent, at: $0) }
    }

    func copy(from url: URL, to parent: OutlineNode, at index: Int) throws -> OutlineNode {
        try place(in: parent, at: index) { try store.copyDocument(from: url, to: parent, at: $0) }
    }

    func rename(_ node: OutlineNode, to title: String) throws {
        guard let parent = node.parent else { return }
        let old = node.pathKey
        try store.rename(node, to: title, uniquify: false)
        store.syncTitleLine(of: node)
        layout.rekey(from: old, to: node.pathKey)
        layout.reconcile(with: root)
    }

    func delete(_ node: OutlineNode) throws {
        guard let parent = node.parent else { return }
        try store.delete(node)
        layout.reconcile(with: root)
    }

    /// `index` counts the map's siblings without the node itself.
    func move(_ node: OutlineNode, to parent: OutlineNode, at index: Int) throws {
        guard let oldParent = node.parent, parent !== node, !node.isAncestor(of: parent) else { return }
        if parent === oldParent {
            var titles = children(of: parent).filter { $0 !== node }.map(\.title)
            titles.insert(node.title, at: max(0, min(index, titles.count)))
            layout.setOrder(titles, of: parent)
            return
        }
        _ = try place(in: parent, at: index) {
            let old = node.pathKey
            try store.move(node, to: parent, at: $0)
            layout.rekey(from: old, to: node.pathKey)
            return node
        }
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
