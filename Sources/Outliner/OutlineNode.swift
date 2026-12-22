import Foundation

/// One document in the hierarchy.
///
/// On disk a node is `<container>/<title>.md`. If it has children, they live in
/// the sibling folder `<container>/<title>/`. All paths are derived from the
/// tree, so renaming or moving a node only has to update `title` / `parent`.
final class OutlineNode: NSObject {
    var title: String
    weak var parent: OutlineNode?
    var children: [OutlineNode] = []
    /// Hashtags found in the document (lower-cased).
    var tags: Set<String> = []
    /// Document text folded for searching (lower-case, without accents).
    var searchText: String = ""

    /// Only set for the invisible root node.
    private let rootFolder: URL?

    init(title: String) {
        self.title = title
        self.rootFolder = nil
    }

    init(rootFolder: URL) {
        self.title = rootFolder.lastPathComponent
        self.rootFolder = rootFolder
    }

    var isRoot: Bool { rootFolder != nil }

    /// Folder that contains this node's .md file.
    var containerURL: URL { parent?.childrenFolderURL ?? rootFolder! }

    var fileURL: URL {
        containerURL.appendingPathComponent(title).appendingPathExtension("md")
    }

    /// Folder holding this node's children.
    var childrenFolderURL: URL {
        rootFolder ?? containerURL.appendingPathComponent(title, isDirectory: true)
    }

    var hasFile: Bool {
        !isRoot && FileManager.default.fileExists(atPath: fileURL.path)
    }

    var hasFolder: Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: childrenFolderURL.path, isDirectory: &isDir) && isDir.boolValue
    }

    var indexInParent: Int? {
        parent?.children.firstIndex { $0 === self }
    }

    /// Titles from the root down to this node (root itself excluded).
    var pathComponents: [String] {
        guard let parent, !isRoot else { return [] }
        return parent.pathComponents + [title]
    }

    var pathKey: String { pathComponents.joined(separator: "/") }

    var depth: Int { pathComponents.count }

    func node(at path: [String]) -> OutlineNode? {
        guard let first = path.first else { return self }
        guard let child = children.first(where: { $0.title == first }) else { return nil }
        return child.node(at: Array(path.dropFirst()))
    }

    func isAncestor(of other: OutlineNode) -> Bool {
        var p = other.parent
        while let cur = p {
            if cur === self { return true }
            p = cur.parent
        }
        return false
    }

    /// This node and all descendants, depth-first.
    var subtree: [OutlineNode] { [self] + children.flatMap(\.subtree) }

    var descendantCount: Int {
        children.reduce(children.count) { $0 + $1.descendantCount }
    }
}
