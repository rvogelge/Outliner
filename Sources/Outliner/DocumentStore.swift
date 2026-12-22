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

    func loadChildren(of node: OutlineNode) {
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
            if docs.contains(name) {
                let text = read(child)
                child.tags = Tags.extract(from: text)
                child.searchText = Self.fold(text)
            }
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

    /// Case- and accent-insensitive form for searching.
    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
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

    /// Sets the title line: replaces the first line if it is a heading, otherwise puts the
    /// title above the existing text (so a first paragraph is never lost).
    static func withTitleLine(_ text: String, title: String) -> String {
        let first = firstLine(of: text).trimmingCharacters(in: .whitespaces)
        let isHeading = first.hasPrefix("#") && (first.drop { $0 == "#" }.first.map { $0 == " " } ?? true)
        if isHeading || first.isEmpty && text.isEmpty {
            return replacingFirstLine(in: text, with: "# \(title)")
        }
        return "# \(title)\n\n" + text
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
        node.searchText = Self.fold(text)
        let tags = Tags.extract(from: text)
        if tags != node.tags {
            node.tags = tags
            tagsChanged = true
        }
        didMutate?()
    }

    // MARK: - Tags

    /// Set when a write changed some document's tags; read with `consumeTagsChanged()`.
    private var tagsChanged = false

    func consumeTagsChanged() -> Bool {
        defer { tagsChanged = false }
        return tagsChanged
    }

    /// All tags with the number of documents that carry them, sorted by name.
    func allTags() -> [(name: String, count: Int)] {
        let docs = root.subtree.filter { !$0.isRoot && !$0.tags.isEmpty }
        let names = Set(docs.flatMap(\.tags))
        // Count what filtering by the tag shows, so nested tags (tag/sub) count for "tag" too.
        return names.map { name in (name, docs.filter { Tags.matches($0.tags, name) }.count) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Renames (or with `new == nil` removes) a tag in every document. Returns the changed nodes.
    @discardableResult
    func replaceTag(_ old: String, with new: String?) -> [OutlineNode] {
        var changed: [OutlineNode] = []
        for node in root.subtree where Tags.matches(node.tags, old) {
            let text = read(node)
            let updated = Tags.replacing(old, with: new, in: text)
            if updated != text, (try? write(updated, to: node)) != nil { changed.append(node) }
        }
        tagsChanged = true
        return changed
    }

    /// Makes the first line of the file match the node's (file) title.
    func syncTitleLine(of node: OutlineNode) {
        guard node.hasFile else { return }
        syncTitleLine(fileURL: node.fileURL, title: node.title)
    }

    private func syncTitleLine(fileURL: URL, title: String) {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return }
        guard Self.fileTitle(of: text) != title else { return }
        let updated = Self.withTitleLine(text, title: title)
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
        if hadFile { carryImages(of: node, from: oldParent.childrenFolderURL) }
        writeOrder(of: oldParent)
        writeOrder(of: newParent)
        removeFolderIfEmpty(oldParent)
        didMutate?()
    }

    func delete(_ node: OutlineNode) throws {
        guard let parent = node.parent else { return }
        let images = node.hasFile ? ImageRefs.localFiles(in: read(node)) : []
        if node.hasFile { try fm.trashItem(at: node.fileURL, resultingItemURL: nil) }
        let folder = parent.childrenFolderURL
        for name in Set(images) where !isImageReferenced(name, in: folder, except: nil) {
            let url = folder.appendingPathComponent(name)
            if fm.fileExists(atPath: url.path) { try? fm.trashItem(at: url, resultingItemURL: nil) }
        }
        if node.hasFolder { try fm.trashItem(at: node.childrenFolderURL, resultingItemURL: nil) }
        parent.children.removeAll { $0 === node }
        writeOrder(of: parent)
        removeFolderIfEmpty(parent)
        didMutate?()
    }

    // MARK: - Copying

    /// Copies a document file (with its children folder and its images) into `parent`.
    func copyDocument(from src: URL, to parent: OutlineNode, at index: Int) throws -> OutlineNode {
        let srcDir = src.deletingLastPathComponent()
        let baseTitle = src.deletingPathExtension().lastPathComponent
        let srcFolder = srcDir.appendingPathComponent(baseTitle, isDirectory: true)
        var isDir: ObjCBool = false
        let hasFolder = fm.fileExists(atPath: srcFolder.path, isDirectory: &isDir) && isDir.boolValue
        let hasFile = fm.fileExists(atPath: src.path)
        guard hasFile || hasFolder else { throw CocoaError(.fileNoSuchFile) }

        try ensureFolder(for: parent)
        let title = uniqueTitle(Self.sanitize(baseTitle).isEmpty ? "Untitled" : Self.sanitize(baseTitle),
                                in: parent, excluding: nil)
        let dest = parent.childrenFolderURL

        // Stage in a temporary folder first: copying a document into its own subtree must not recurse.
        let stage = fm.temporaryDirectory.appendingPathComponent("outliner-copy-\(UUID().uuidString)")
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stage) }
        if hasFile { try fm.copyItem(at: src, to: stage.appendingPathComponent(title).appendingPathExtension("md")) }
        if hasFolder { try fm.copyItem(at: srcFolder, to: stage.appendingPathComponent(title, isDirectory: true)) }
        if hasFile {
            try fm.moveItem(at: stage.appendingPathComponent(title).appendingPathExtension("md"),
                            to: dest.appendingPathComponent(title).appendingPathExtension("md"))
        }
        if hasFolder {
            try fm.moveItem(at: stage.appendingPathComponent(title, isDirectory: true),
                            to: dest.appendingPathComponent(title, isDirectory: true))
        }

        let node = OutlineNode(title: title)
        node.parent = parent
        parent.children.insert(node, at: max(0, min(index, parent.children.count)))
        loadChildren(of: node)
        if hasFile {
            if title != baseTitle { syncTitleLine(of: node) }
            copyImages(of: node, from: srcDir)
        }
        writeOrder(of: parent)
        didMutate?()
        return node
    }

    // MARK: - Importing Markdown files

    /// Imports a .md file (with its same-named children folder and linked images) or a folder.
    func importMarkdown(from url: URL, to parent: OutlineNode, at index: Int) throws -> OutlineNode {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { throw CocoaError(.fileNoSuchFile) }
        let node = isDir.boolValue
            ? try importFolder(url, to: parent, at: index)
            : try copyDocument(from: url, to: parent, at: index)
        for n in node.subtree where n.hasFile { normalizeImported(n) }
        return node
    }

    /// A plain folder: it becomes a document, its .md files and sub-folders its children.
    private func importFolder(_ folder: URL, to parent: OutlineNode, at index: Int) throws -> OutlineNode {
        let node = try createDocument(titled: Self.sanitize(folder.lastPathComponent).isEmpty ? "Untitled"
                                      : Self.sanitize(folder.lastPathComponent), in: parent, at: index)
        let items = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
                                                 options: [.skipsHiddenFiles])) ?? []
        let docs = items.filter { $0.pathExtension.lowercased() == "md" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let docNames = Set(docs.map { $0.deletingPathExtension().lastPathComponent })
        let dirs = items.filter {
            let v = try? $0.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            return v?.isDirectory == true && v?.isPackage != true && !docNames.contains($0.lastPathComponent)
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        var i = 0
        for doc in docs { _ = try copyDocument(from: doc, to: node, at: i); i += 1 }
        for dir in dirs where containsMarkdown(dir) { _ = try importFolder(dir, to: node, at: i); i += 1 }
        return node
    }

    private func containsMarkdown(_ dir: URL) -> Bool {
        guard let e = fm.enumerator(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return false }
        return e.contains { ($0 as? URL)?.pathExtension.lowercased() == "md" }
    }

    /// Makes an imported file follow the rules: UTF-8, first line "# Title", file named after it.
    /// A leading "# Heading" wins as the title; otherwise the file name is used.
    private func normalizeImported(_ node: OutlineNode) {
        var text = read(node)
        if text.isEmpty, let data = try? Data(contentsOf: node.fileURL), !data.isEmpty {
            var used: String.Encoding = .isoLatin1
            text = (try? String(contentsOf: node.fileURL, usedEncoding: &used))
                ?? String(data: data, encoding: .isoLatin1) ?? ""
            try? write(text, to: node)
        }
        let first = Self.firstLine(of: text).trimmingCharacters(in: .whitespaces)
        if first.hasPrefix("# ") {
            let heading = Self.fileTitle(of: text)
            if !heading.isEmpty, heading != node.title { _ = try? rename(node, to: heading, uniquify: true) }
        }
        syncTitleLine(of: node)
    }

    /// New document from plain text (first line = title).
    func createDocument(fromText text: String, in parent: OutlineNode, at index: Int) throws -> OutlineNode {
        let title = Self.fileTitle(of: text)
        let node = try createDocument(titled: title.isEmpty ? "Untitled" : title, in: parent, at: index)
        let firstIsTitle = !title.isEmpty
        let body = firstIsTitle
            ? Self.replacingFirstLine(in: text, with: "# \(node.title)")
            : "# \(node.title)\n\n" + text
        try write(body.hasSuffix("\n") ? body : body + "\n", to: node)
        return node
    }

    /// Copies images the node links to from `srcDir` into its folder (if not there yet).
    private func copyImages(of node: OutlineNode, from srcDir: URL) {
        let destDir = node.containerURL
        guard srcDir.standardizedFileURL != destDir.standardizedFileURL else { return }
        var text = read(node)
        var changed = false
        for name in Set(ImageRefs.localFiles(in: text)) {
            let src = srcDir.appendingPathComponent(name)
            guard fm.fileExists(atPath: src.path) else { continue }
            var dest = destDir.appendingPathComponent(name)
            if fm.fileExists(atPath: dest.path) {
                if fm.contentsEqual(atPath: src.path, andPath: dest.path) { continue }
                dest = ImageRefs.uniqueURL(in: destDir, name: (name as NSString).deletingPathExtension,
                                           ext: (name as NSString).pathExtension)
            }
            guard (try? fm.copyItem(at: src, to: dest)) != nil else { continue }
            if dest.lastPathComponent != name {
                text = ImageRefs.renaming(name, to: dest.lastPathComponent, in: text)
                changed = true
            }
        }
        if changed { try? write(text, to: node) }
    }

    // MARK: - Images next to documents

    /// Does any document in `folder` (other than `except`) link to the image?
    private func isImageReferenced(_ name: String, in folder: URL, except: URL?) -> Bool {
        let docs = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return docs.contains { url in
            url.pathExtension.lowercased() == "md" && url.standardizedFileURL != except?.standardizedFileURL
                && ImageRefs.localFiles(in: (try? String(contentsOf: url, encoding: .utf8)) ?? "").contains(name)
        }
    }

    /// After a document moved folders: bring its images along (copy, and remove the
    /// original when no other document there uses it). Renames clashing images.
    private func carryImages(of node: OutlineNode, from oldFolder: URL) {
        let newFolder = node.containerURL
        guard oldFolder.standardizedFileURL != newFolder.standardizedFileURL else { return }
        var text = read(node)
        var changed = false
        for name in Set(ImageRefs.localFiles(in: text)) {
            let src = oldFolder.appendingPathComponent(name)
            guard fm.fileExists(atPath: src.path) else { continue }
            var dest = newFolder.appendingPathComponent(name)
            if fm.fileExists(atPath: dest.path) {
                if fm.contentsEqual(atPath: src.path, andPath: dest.path) {
                    if !isImageReferenced(name, in: oldFolder, except: nil) { try? fm.removeItem(at: src) }
                    continue
                }
                let ext = (name as NSString).pathExtension
                dest = ImageRefs.uniqueURL(in: newFolder, name: (name as NSString).deletingPathExtension, ext: ext)
            }
            do { try fm.copyItem(at: src, to: dest) } catch { continue }
            if !isImageReferenced(name, in: oldFolder, except: nil) { try? fm.removeItem(at: src) }
            if dest.lastPathComponent != name {
                text = ImageRefs.renaming(name, to: dest.lastPathComponent, in: text)
                changed = true
            }
        }
        if changed { try? write(text, to: node) }
        didMutate?()
    }

    /// Renames an image file and updates links in every document of the folder.
    func renameImage(_ old: String, to new: String, in folder: URL) throws {
        try safeMove(folder.appendingPathComponent(old), to: folder.appendingPathComponent(new))
        let docs = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        for url in docs where url.pathExtension.lowercased() == "md" {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let updated = ImageRefs.renaming(old, to: new, in: text)
            if updated != text { try? updated.write(to: url, atomically: true, encoding: .utf8) }
        }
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
