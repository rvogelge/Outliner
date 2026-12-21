import Foundation

enum StoreError: LocalizedError {
    case nameExists(String)

    var errorDescription: String? {
        switch self {
        case .nameExists(let name):
            return "A document named “\(name)” already exists at this level."
        }
    }
}

/// All file-system operations. Keeps the in-memory tree and the disk in sync.
final class DocumentStore {
    static let orderFileName = ".outliner.json"
    private static let ignorableFolderContents: Set<String> = [orderFileName, ".DS_Store"]

    let root: OutlineNode
    /// Called after every write so the file watcher can ignore our own changes.
    var didMutate: (() -> Void)?

    private let fm = FileManager.default

    init(rootURL: URL) {
        root = OutlineNode(rootFolder: rootURL)
        try? fm.createDirectory(at: rootURL, withIntermediateDirectories: true)
        reload()
    }

    // MARK: - Loading

    func reload() {
        loadChildren(of: root)
    }

    private func loadChildren(of node: OutlineNode) {
        let folder = node.childrenFolderURL
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey]
        guard let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                      options: [.skipsHiddenFiles]) else {
            node.children = []
            return
        }
        var docs = Set<String>()
        var dirs = Set<String>()
        for url in items {
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true {
                if values?.isPackage != true { dirs.insert(url.lastPathComponent) }
            } else if url.pathExtension.lowercased() == "md" {
                docs.insert(url.deletingPathExtension().lastPathComponent)
            }
        }
        let names = docs.union(dirs)
        var seen = Set<String>()
        var ordered: [String] = []
        for name in readOrder(in: folder) where names.contains(name) && !seen.contains(name) {
            ordered.append(name)
            seen.insert(name)
        }
        ordered += names.subtracting(seen).sorted { $0.localizedStandardCompare($1) == .orderedAscending }

        node.children = ordered.map { name in
            let child = OutlineNode(title: name)
            child.parent = node
            if dirs.contains(name) { loadChildren(of: child) }
            return child
        }
    }

    // MARK: - Order file (sibling order is not something a file system keeps)

    private struct OrderFile: Codable { var order: [String] }

    func readOrder(in folder: URL) -> [String] {
        let url = folder.appendingPathComponent(Self.orderFileName)
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(OrderFile.self, from: data) else { return [] }
        return file.order
    }

    private func writeOrder(_ order: [String], in folder: URL) {
        let url = folder.appendingPathComponent(Self.orderFileName)
        if order.isEmpty {
            try? fm.removeItem(at: url)
        } else {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted]
            try? encoder.encode(OrderFile(order: order)).write(to: url, options: .atomic)
        }
        didMutate?()
    }

    func writeOrder(of node: OutlineNode) {
        guard node.hasFolder else { return }
        writeOrder(node.children.map(\.title), in: node.childrenFolderURL)
    }

    // MARK: - Titles

    /// Turns a document title into something usable as a file name.
    static func sanitize(_ raw: String) -> String {
        var t = raw.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while t.hasPrefix(".") { t.removeFirst() }
        if t.count > 200 { t = String(t.prefix(200)) }
        return t.trimmingCharacters(in: .whitespaces)
    }

    static func firstLine(of text: String) -> String {
        String(text.prefix { !$0.isNewline })
    }

    /// "# My Title" -> "My Title"
    static func title(fromFirstLine line: String) -> String {
        var t = Substring(line)
        while t.first == "#" { t = t.dropFirst() }
        return t.trimmingCharacters(in: .whitespaces)
    }

    static func fileTitle(of text: String) -> String {
        sanitize(title(fromFirstLine: firstLine(of: text)))
    }

    static func replacingFirstLine(in text: String, with line: String) -> String {
        if let idx = text.firstIndex(where: { $0.isNewline }) {
            return line + text[idx...]
        }
        return line + "\n\n"
    }

    func isTitleTaken(_ title: String, in parent: OutlineNode, excluding: OutlineNode?) -> Bool {
        let lower = title.lowercased()
        return parent.children.contains { $0 !== excluding && $0.title.lowercased() == lower }
    }

    func uniqueTitle(_ base: String, in parent: OutlineNode, excluding: OutlineNode?) -> String {
        guard isTitleTaken(base, in: parent, excluding: excluding) else { return base }
        var i = 2
        while isTitleTaken("\(base) \(i)", in: parent, excluding: excluding) { i += 1 }
        return "\(base) \(i)"
    }

    // MARK: - Content

    func read(_ node: OutlineNode) -> String {
        (try? String(contentsOf: node.fileURL, encoding: .utf8)) ?? ""
    }

    func write(_ text: String, to node: OutlineNode) throws {
        try fm.createDirectory(at: node.containerURL, withIntermediateDirectories: true)
        try text.write(to: node.fileURL, atomically: true, encoding: .utf8)
        didMutate?()
    }

    /// Makes the first line of the file match the node's (file) title.
    func syncTitleLine(of node: OutlineNode) {
        guard node.hasFile else { return }
        syncTitleLine(fileURL: node.fileURL, title: node.title)
    }

    private func syncTitleLine(fileURL: URL, title: String) {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return }
        guard Self.fileTitle(of: text) != title else { return }
        let updated = Self.replacingFirstLine(in: text, with: "# \(title)")
        try? updated.write(to: fileURL, atomically: true, encoding: .utf8)
        didMutate?()
    }

    // MARK: - Structure

    func createDocument(titled base: String = "Untitled", in parent: OutlineNode, at index: Int) throws -> OutlineNode {
        try ensureFolder(for: parent)
        let title = uniqueTitle(base, in: parent, excluding: nil)
        let node = OutlineNode(title: title)
        node.parent = parent
        try "# \(title)\n\n".write(to: node.fileURL, atomically: true, encoding: .utf8)
        parent.children.insert(node, at: max(0, min(index, parent.children.count)))
        writeOrder(of: parent)
        didMutate?()
        return node
    }

    /// Renames the .md file and the children folder. Returns the title used.
    @discardableResult
    func rename(_ node: OutlineNode, to raw: String, uniquify: Bool) throws -> String {
        var title = Self.sanitize(raw)
        if title.isEmpty { title = "Untitled" }
        guard title != node.title, let parent = node.parent else { return node.title }
        if isTitleTaken(title, in: parent, excluding: node) {
            guard uniquify else { throw StoreError.nameExists(title) }
            title = uniqueTitle(title, in: parent, excluding: node)
        }
        let oldFile = node.fileURL, oldFolder = node.childrenFolderURL
        let hadFile = node.hasFile, hadFolder = node.hasFolder
        let dest = parent.childrenFolderURL
        let newFile = dest.appendingPathComponent(title).appendingPathExtension("md")
        let newFolder = dest.appendingPathComponent(title, isDirectory: true)

        if hadFile { try safeMove(oldFile, to: newFile) }
        if hadFolder {
            do { try safeMove(oldFolder, to: newFolder) } catch {
                if hadFile { try? safeMove(newFile, to: oldFile) }
                throw error
            }
        }
        node.title = title
        writeOrder(of: parent)
        didMutate?()
        return title
    }

    /// Moves a node (with its children folder) to another parent / position.
    func move(_ node: OutlineNode, to newParent: OutlineNode, at index: Int) throws {
        guard let oldParent = node.parent, let oldIndex = node.indexInParent,
              newParent !== node, !node.isAncestor(of: newParent) else { return }

        if newParent === oldParent {
            oldParent.children.remove(at: oldIndex)
            oldParent.children.insert(node, at: max(0, min(index, oldParent.children.count)))
            writeOrder(of: oldParent)
            return
        }

        let oldFile = node.fileURL, oldFolder = node.childrenFolderURL
        let hadFile = node.hasFile, hadFolder = node.hasFolder
        try ensureFolder(for: newParent)
        let title = uniqueTitle(node.title, in: newParent, excluding: node)
        let dest = newParent.childrenFolderURL
        let newFile = dest.appendingPathComponent(title).appendingPathExtension("md")
        let newFolder = dest.appendingPathComponent(title, isDirectory: true)

        if hadFile { try fm.moveItem(at: oldFile, to: newFile) }
        if hadFolder {
            do { try fm.moveItem(at: oldFolder, to: newFolder) } catch {
                if hadFile { try? fm.moveItem(at: newFile, to: oldFile) }
                removeFolderIfEmpty(newParent)
                throw error
            }
        }
        oldParent.children.remove(at: oldIndex)
        let renamed = title != node.title
        node.title = title
        node.parent = newParent
        newParent.children.insert(node, at: max(0, min(index, newParent.children.count)))
        if renamed { syncTitleLine(of: node) }
        writeOrder(of: oldParent)
        writeOrder(of: newParent)
        removeFolderIfEmpty(oldParent)
        didMutate?()
    }

    func delete(_ node: OutlineNode) throws {
        guard let parent = node.parent else { return }
        if node.hasFile { try fm.trashItem(at: node.fileURL, resultingItemURL: nil) }
        if node.hasFolder { try fm.trashItem(at: node.childrenFolderURL, resultingItemURL: nil) }
        parent.children.removeAll { $0 === node }
        writeOrder(of: parent)
        removeFolderIfEmpty(parent)
        didMutate?()
    }

    private func ensureFolder(for node: OutlineNode) throws {
        guard !node.hasFolder else { return }
        try fm.createDirectory(at: node.childrenFolderURL, withIntermediateDirectories: true)
        didMutate?()
    }

    /// A document without children should not keep an (empty) children folder.
    private func removeFolderIfEmpty(_ node: OutlineNode) {
        guard !node.isRoot, node.children.isEmpty, node.hasFolder else { return }
        let contents = (try? fm.contentsOfDirectory(atPath: node.childrenFolderURL.path)) ?? []
        guard contents.allSatisfy({ Self.ignorableFolderContents.contains($0) }) else { return }
        try? fm.removeItem(at: node.childrenFolderURL)
        didMutate?()
        // A folder-only node (no .md) disappears together with its folder.
        if !node.hasFile, let parent = node.parent {
            parent.children.removeAll { $0 === node }
            writeOrder(of: parent)
        }
    }

    /// Move that also works for case-only renames on case-insensitive volumes.
    private func safeMove(_ src: URL, to dst: URL) throws {
        if src.path.lowercased() == dst.path.lowercased() {
            let tmp = src.deletingLastPathComponent().appendingPathComponent(".outliner-tmp-\(UUID().uuidString)")
            try fm.moveItem(at: src, to: tmp)
            try fm.moveItem(at: tmp, to: dst)
        } else {
            try fm.moveItem(at: src, to: dst)
        }
    }

    // MARK: - External renames (Finder etc.)

    /// Somebody renamed a document file or a children folder outside the app:
    /// rename its partner and fix the title line so everything matches again.
    func handleExternalRename(from old: String, to new: String) {
        let oldURL = URL(fileURLWithPath: old).standardizedFileURL
        let newURL = URL(fileURLWithPath: new).standardizedFileURL
        let dir = newURL.deletingLastPathComponent()
        let rootPaths = [root.childrenFolderURL.standardizedFileURL.path,
                         root.childrenFolderURL.resolvingSymlinksInPath().path]
        func canonical(_ p: String) -> String { p.hasPrefix("/private/") ? String(p.dropFirst(8)) : p }
        guard canonical(oldURL.deletingLastPathComponent().path) == canonical(dir.path),
              rootPaths.contains(where: { canonical(dir.path).hasPrefix(canonical($0)) }),
              !fm.fileExists(atPath: oldURL.path), fm.fileExists(atPath: newURL.path) else { return }

        var isDir: ObjCBool = false
        fm.fileExists(atPath: newURL.path, isDirectory: &isDir)
        let oldName: String, newName: String
        if isDir.boolValue {
            oldName = oldURL.lastPathComponent
            newName = newURL.lastPathComponent
            let oldDoc = dir.appendingPathComponent(oldName).appendingPathExtension("md")
            let newDoc = dir.appendingPathComponent(newName).appendingPathExtension("md")
            if fm.fileExists(atPath: oldDoc.path), !fm.fileExists(atPath: newDoc.path) {
                try? fm.moveItem(at: oldDoc, to: newDoc)
            }
            syncTitleLine(fileURL: newDoc, title: newName)
        } else if newURL.pathExtension.lowercased() == "md" {
            oldName = oldURL.deletingPathExtension().lastPathComponent
            newName = newURL.deletingPathExtension().lastPathComponent
            let oldFolder = dir.appendingPathComponent(oldName, isDirectory: true)
            let newFolder = dir.appendingPathComponent(newName, isDirectory: true)
            var oldIsDir: ObjCBool = false
            if fm.fileExists(atPath: oldFolder.path, isDirectory: &oldIsDir), oldIsDir.boolValue,
               !fm.fileExists(atPath: newFolder.path) {
                try? fm.moveItem(at: oldFolder, to: newFolder)
            }
            syncTitleLine(fileURL: newURL, title: newName)
        } else {
            return
        }
        var order = readOrder(in: dir)
        if let i = order.firstIndex(of: oldName) {
            order[i] = newName
            writeOrder(order, in: dir)
        }
    }
}
