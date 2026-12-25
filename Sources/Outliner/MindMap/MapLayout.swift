import CryptoKit
import Foundation

/// Side of the map's root a main branch grows from.
enum MapSide: String, Codable, CaseIterable {
    case right, left, top, bottom

    var isHorizontal: Bool { self == .right || self == .left }

    /// Place on the clockwise ring of main branches, which starts at the top right:
    /// down the right side, along the bottom to the left, up the left side, along the top to the right.
    var ringRank: Int {
        switch self { case .right: return 0; case .bottom: return 1; case .left: return 2; case .top: return 3 }
    }

    /// Left and bottom are walked against the screen's reading direction (bottom → top, right → left).
    var isRingReversed: Bool { self == .left || self == .bottom }
    var opposite: MapSide {
        switch self { case .right: return .left; case .left: return .right; case .top: return .bottom; case .bottom: return .top }
    }

    /// Turns an arrow on screen into the navigator's meaning on this side
    /// (.up/.down = previous/next sibling, .left/.right = out/in a level).
    func meaning(of arrow: MoveDirection) -> MoveDirection {
        switch (self, arrow) {
        case (.right, _), (.left, .up), (.left, .down): return arrow
        case (.left, .left), (.top, .up), (.bottom, .down): return .right
        case (.left, .right), (.top, .down), (.bottom, .up): return .left
        case (_, .left): return .up
        case (_, .right): return .down
        }
    }
}

/// How mind maps present the outline: sides, unfolded nodes and colours.
///
/// Kept in its own file per root folder, outside the outline
/// (`~/Library/Application Support/Outliner/Mind Maps/<root>-<hash>.json`). Nodes are identified by
/// path, so all maps of the outline share it. The order of siblings is always the navigator's:
/// main branches follow it clockwise from the top right, so the sides always form one ring.
final class MapLayout {
    private struct File: Codable, Equatable {
        var version = 2
        var root: String
        /// Former map-only sibling order; no longer used (the navigator's order counts).
        var order: [String: [String]] = [:]
        var expanded: Set<String> = []
        /// Colour and side of the nodes that are main branches of some map.
        var colors: [String: Int] = [:]
        var sides: [String: MapSide] = [:]
        /// All paths at the last save; used to recognise renames and moves.
        var known: Set<String> = []

        init(root: String) { self.root = root }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            root = try c.decode(String.self, forKey: .root)
            order = try c.decodeIfPresent([String: [String]].self, forKey: .order) ?? [:]
            expanded = try c.decodeIfPresent(Set<String>.self, forKey: .expanded) ?? []
            colors = try c.decodeIfPresent([String: Int].self, forKey: .colors) ?? [:]
            sides = try c.decodeIfPresent([String: MapSide].self, forKey: .sides) ?? [:]
            known = try c.decodeIfPresent(Set<String>.self, forKey: .known) ?? []
        }
    }

    /// `-MindMapLayouts <path>` on the command line overrides the folder (used by the self-test).
    static var defaultDirectory: URL {
        if let path = UserDefaults.standard.string(forKey: "MindMapLayouts") { return URL(fileURLWithPath: path, isDirectory: true) }
        return support.appendingPathComponent("Outliner/Mind Maps", isDirectory: true)
    }
    private static var support: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0] }
    /// Layouts of the former stand-alone Mindmap app; read once, never changed.
    static var legacyDirectory: URL { support.appendingPathComponent("Mindmap", isDirectory: true) }

    static let colorCount = 8
    let url: URL
    private var file: File
    private var saved: File?

    init(rootURL: URL, directory: URL = MapLayout.defaultDirectory, legacy: URL = MapLayout.legacyDirectory) {
        let path = rootURL.standardizedFileURL.path
        let hash = SHA256.hash(data: Data(path.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
        url = directory.appendingPathComponent("\(rootURL.lastPathComponent)-\(hash).json")
        file = File(root: path)
        guard let data = try? Data(contentsOf: url) else {
            if let old = try? Data(contentsOf: legacy.appendingPathComponent(url.lastPathComponent)),
               let stored = try? JSONDecoder().decode(File.self, from: old) { file = stored }
            return
        }
        if let stored = try? JSONDecoder().decode(File.self, from: data) {
            file = stored
            saved = stored
        } else {
            // Unreadable: keep it aside instead of overwriting it.
            let aside = url.appendingPathExtension("unreadable")
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.moveItem(at: url, to: aside)
        }
    }

    func save() throws {
        guard file != saved else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(file).write(to: url, options: .atomic)
        saved = file
    }

    // MARK: - Order

    /// Children in the navigator's order (maps and navigator share one order).
    func children(of parent: OutlineNode) -> [OutlineNode] { parent.children }

    // MARK: - Folding, colours, sides

    func isExpanded(_ node: OutlineNode) -> Bool { node.isRoot || file.expanded.contains(node.pathKey) }

    func setExpanded(_ expanded: Bool, _ node: OutlineNode) {
        guard !node.isRoot else { return }
        if expanded { file.expanded.insert(node.pathKey) } else { file.expanded.remove(node.pathKey) }
    }

    func color(of branch: OutlineNode) -> Int { file.colors[branch.pathKey] ?? 0 }
    func side(of branch: OutlineNode) -> MapSide { file.sides[branch.pathKey] ?? .right }
    func setSide(_ side: MapSide, of branch: OutlineNode) { file.sides[branch.pathKey] = side }

    /// Gives the main branches of a map colours and sides where they have none (the first half goes
    /// right, the rest left; later additions join their neighbour), then keeps the ring: going through
    /// the branches in the navigator's order, the sides follow clockwise (right, bottom, left, top),
    /// each side keeping its number of branches.
    func prepare(root: OutlineNode) {
        let branches = children(of: root)
        let isNew = !branches.contains { file.sides[$0.pathKey] != nil }
        for (i, node) in branches.enumerated() {
            let key = node.pathKey
            if file.sides[key] == nil {
                file.sides[key] = isNew ? (i < (branches.count + 1) / 2 ? .right : .left)
                    : i > 0 ? side(of: branches[i - 1]) : branches.dropFirst().compactMap { file.sides[$0.pathKey] }.first ?? .right
            }
            if file.colors[key] == nil {
                let used = Dictionary(grouping: branches.compactMap { file.colors[$0.pathKey] }, by: { $0 }).mapValues(\.count)
                file.colors[key] = (0..<Self.colorCount).min { (used[$0] ?? 0, $0) < (used[$1] ?? 0, $1) }
            }
        }
        // The ring: each side keeps its number of branches, filled in the navigator's order clockwise
        // (right, bottom, left, top). A branch moved in the navigator moves along the ring.
        var counts = Dictionary(grouping: branches, by: { side(of: $0) }).mapValues(\.count)
        var ring = MapSide.allCases.sorted { $0.ringRank < $1.ringRank }.makeIterator()
        var current = ring.next()!
        for node in branches {
            while counts[current, default: 0] == 0, let next = ring.next() { current = next }
            file.sides[node.pathKey] = current
            counts[current, default: 0] -= 1
        }
    }

    // MARK: - Following the tree

    /// A node got a new path: everything stored for it and its descendants moves along.
    func rekey(from old: String, to new: String) {
        guard old != new else { return }
        func map(_ p: String) -> String {
            p == old ? new : p.hasPrefix(old + "/") ? new + p.dropFirst(old.count) : p
        }
        file.expanded = Set(file.expanded.map(map))
        file.known = Set(file.known.map(map))
        let oldParent = Self.split(old).parent, newParent = Self.split(new).parent
        file.colors = Dictionary(file.colors.map { (map($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
        file.sides = Dictionary(file.sides.map { (map($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
        // Under another parent the old side means nothing.
        if oldParent != newParent { file.sides[new] = nil }
    }

    /// Brings the layout in line with the tree: follows renames and moves made in the main window or
    /// Finder, and forgets deleted nodes.
    func reconcile(with root: OutlineNode) {
        // An empty tree is more likely an unavailable folder than a deleted outline.
        guard !root.children.isEmpty else { return }
        let current = Set(root.subtree.filter { !$0.isRoot }.map(\.pathKey))
        if !file.known.isEmpty {
            func topmost(_ paths: Set<String>) -> [String] { paths.filter { !paths.contains(Self.split($0).parent) } }
            var gone = topmost(file.known.subtracting(current)), added = topmost(current.subtracting(file.known))
            func follow(_ key: (String) -> String) {
                let g = Dictionary(grouping: gone, by: key), a = Dictionary(grouping: added, by: key)
                for (k, from) in g {
                    guard from.count == 1, let to = a[k], to.count == 1 else { continue }
                    rekey(from: from[0], to: to[0])
                    gone.removeAll { $0 == from[0] }
                    added.removeAll { $0 == to[0] }
                }
            }
            follow { Self.split($0).parent }   // renamed in place
            follow { Self.split($0).title }    // moved to another parent
        }
        file.known = current
        file.expanded.formIntersection(current)
        file.order = [:]   // the navigator's order counts
        file.colors = file.colors.filter { current.contains($0.key) }
        file.sides = file.sides.filter { current.contains($0.key) }
    }

    private static func split(_ path: String) -> (parent: String, title: String) {
        guard let i = path.lastIndex(of: "/") else { return ("", path) }
        return (String(path[..<i]), String(path[path.index(after: i)...]))
    }
}
