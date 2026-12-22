import Foundation

/// A folder (or, at the top level, an account) in Apple Notes.
final class NotesFolder: NSObject {
    let id: String
    let name: String
    let noteCount: Int
    let isAccount: Bool
    var children: [NotesFolder] = []
    var checked = true

    init(id: String, name: String, noteCount: Int, isAccount: Bool) {
        self.id = id
        self.name = name
        self.noteCount = noteCount
        self.isAccount = isAccount
    }

    var totalCount: Int { children.reduce(noteCount) { $0 + $1.totalCount } }

    func setChecked(_ value: Bool) {
        checked = value
        children.forEach { $0.setChecked(value) }
    }

    /// Folder ids to fetch: every checked folder below (and including) this one.
    var checkedFolderIDs: [String] {
        (checked && !isAccount ? [id] : []) + children.flatMap(\.checkedFolderIDs)
    }
}

struct ImportedNote: Decodable {
    let name: String
    let body: String
    let created: Date?
    let modified: Date?
    let locked: Bool
}

enum NotesImportError: LocalizedError {
    case notAuthorized
    case scriptFailed(String)

    var errorDescription: String? {
        switch self {
        case .notAuthorized:
            return "Outliner is not allowed to control Notes. Allow it in System Settings › Privacy & Security › Automation, then try again."
        case .scriptFailed(let message):
            return "Notes could not be read: \(message)"
        }
    }
}

/// Talks to Notes through JavaScript for Automation (osascript).
enum NotesImporter {
    private static let recentlyDeletedNames: Set<String> = [
        "Recently Deleted", "Zuletzt gelöscht", "Suppressions récentes", "Eliminados recientemente",
    ]

    // MARK: Listing

    private struct RawFolder: Decodable {
        let id: String
        let name: String
        let parent: String?
        let account: String
        let count: Int
    }

    private static let listScript = #"""
    function run() {
      const N = Application('Notes');
      const out = [];
      const seen = {};
      function add(f, parent, account) {
        const id = f.id();
        if (seen[id]) return;
        seen[id] = true;
        let count = 0;
        try { count = f.notes.length; } catch (e) {}
        out.push({ id: id, name: f.name(), parent: parent, account: account, count: count });
        let subs = [];
        try { subs = f.folders(); } catch (e) {}
        subs.forEach(s => add(s, id, account));
      }
      N.accounts().forEach(a => {
        const account = a.name();
        a.folders().forEach(f => {
          let parent = null;
          try {
            const c = f.container();
            if (c.class() === 'folder') parent = c.id();
          } catch (e) {}
          add(f, parent, account);
        });
      });
      return JSON.stringify(out);
    }
    """#

    /// Returns one node per account, each holding its folder tree.
    static func listFolders() throws -> [NotesFolder] {
        let data = try runJXA(listScript, arguments: [])
        let raw = try JSONDecoder().decode([RawFolder].self, from: data)

        var folders: [String: NotesFolder] = [:]
        for r in raw {
            let f = NotesFolder(id: r.id, name: r.name, noteCount: r.count, isAccount: false)
            f.checked = !recentlyDeletedNames.contains(r.name)
            folders[r.id] = f
        }
        var accounts: [NotesFolder] = []
        for r in raw {
            guard let f = folders[r.id] else { continue }
            if let p = r.parent, let parent = folders[p] {
                if !parent.children.contains(f) { parent.children.append(f) }
            } else {
                var account = accounts.first { $0.name == r.account }
                if account == nil {
                    account = NotesFolder(id: "account:" + r.account, name: r.account, noteCount: 0, isAccount: true)
                    accounts.append(account!)
                }
                account!.children.append(f)
            }
        }
        // A folder may have been listed at the top before its parent was seen.
        let nested = Set(folders.values.flatMap { $0.children.map(ObjectIdentifier.init) })
        for a in accounts { a.children.removeAll { nested.contains(ObjectIdentifier($0)) } }
        return accounts
    }

    // MARK: Fetching notes

    private static let fetchScript = #"""
    ObjC.import('Foundation');
    let imageFolder = '', imageCount = 0;
    const extensions = { jpeg: 'jpg', jpg: 'jpg', png: 'png', gif: 'gif', heic: 'heic', heif: 'heic',
                         tiff: 'tiff', webp: 'webp', bmp: 'bmp', 'svg+xml': 'svg' };
    // Writes each embedded (base64) image to the image folder and points its <img> there.
    function saveImages(body, attachmentNames) {
      if (body.indexOf('src="data:image/') < 0) return body.replace(/<img[^>]*>/gi, '<img>');
      let names = [];
      try { names = attachmentNames() || []; } catch (e) {}
      let n = 0;
      return body.replace(/<img\b[^>]*?src="data:image\/([a-zA-Z0-9.+-]+);base64,([^"]*)"[^>]*>/gi, (all, type, b64) => {
        const name = names[n++] || '';
        const ext = extensions[type.toLowerCase()] || type.toLowerCase();
        const path = imageFolder + '/' + (++imageCount) + '.' + ext;
        const data = $.NSData.alloc.initWithBase64EncodedStringOptions($(b64.replace(/\s+/g, '')), 1);
        if (data.isNil() || !data.writeToFileAtomically($(path), true)) return '<img>';
        const url = $.NSURL.fileURLWithPath($(path)).absoluteString.js;
        const label = String(name).replace(/\.[^.]*$/, '').replace(/[&"<>]/g, '');
        return '<img src="' + url + '" data-name="' + label + '">';
      }).replace(/<img(?![^>]*src="file:)[^>]*>/gi, '<img>');
    }

    function run(argv) {
      imageFolder = argv.shift();
      const N = Application('Notes');
      const byId = {};
      function walk(f) { byId[f.id()] = f; try { f.folders().forEach(walk); } catch (e) {} }
      N.accounts().forEach(a => a.folders().forEach(walk));
      const res = {};
      argv.forEach(id => {
        const folder = byId[id];
        if (!folder) { res[id] = []; return; }
        const notes = folder.notes;
        let items = [];
        try {
          const names = notes.name(), bodies = notes.body(), created = notes.creationDate(),
                modified = notes.modificationDate(), locked = notes.passwordProtected();
          items = names.map((n, i) => ({ name: n, body: locked[i] ? '' : bodies[i],
                                         created: created[i], modified: modified[i], locked: locked[i] }));
        } catch (e) {
          items = [];
          notes().forEach(n => {
            const item = { name: '', body: '', created: null, modified: null, locked: false };
            try {
              item.name = n.name();
              item.locked = n.passwordProtected();
              item.created = n.creationDate();
              item.modified = n.modificationDate();
              if (!item.locked) item.body = saveImages(n.body(), () => n.attachments.name());
            } catch (e2) { item.locked = true; }
            items.push(item);
          });
        }
        items.forEach((it, i) => { it.body = saveImages(it.body || '', () => notes[i].attachments.name()); });
        res[id] = items;
      });
      return JSON.stringify(res);
    }
    """#

    /// Where the fetch script saves the notes' images until `write` moves them into the outline.
    private static var imageFolder: URL?

    static func fetchNotes(folderIDs: [String]) throws -> [String: [ImportedNote]] {
        guard !folderIDs.isEmpty else { return [:] }
        removeImageFolder()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("outliner-notes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        imageFolder = folder
        let data = try runJXA(fetchScript, arguments: [folder.path] + folderIDs)
        let decoder = JSONDecoder()
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        decoder.dateDecodingStrategy = .custom { d in
            let s = try d.singleValueContainer().decode(String.self)
            if let date = iso.date(from: s) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: d.codingPath, debugDescription: "bad date \(s)"))
        }
        return try decoder.decode([String: [ImportedNote]].self, from: data)
    }

    // MARK: Writing into the outline

    struct Summary {
        var folders = 0
        var notes = 0
        var skippedLocked = 0
        var images = 0
        var firstCreated: OutlineNode?
    }

    /// Creates one document per checked folder and one child document per note.
    static func write(accounts: [NotesFolder], notes: [String: [ImportedNote]],
                      into target: OutlineNode, store: DocumentStore) throws -> Summary {
        var summary = Summary()
        let date = DateFormatter.localizedString(from: Date(), dateStyle: .medium, timeStyle: .short)

        func add(_ folder: NotesFolder, under parent: OutlineNode) throws {
            guard folder.checked, !folder.isAccount else {
                for c in folder.children { try add(c, under: parent) }
                return
            }
            let folderNode = try store.createDocument(titled: title(folder.name), in: parent, at: parent.children.count)
            try store.write("# \(folderNode.title)\n\nImported from the Apple Notes folder “\(folder.name)” on \(date).\n",
                            to: folderNode)
            summary.folders += 1
            if summary.firstCreated == nil { summary.firstCreated = folderNode }

            for note in notes[folder.id] ?? [] {
                if note.locked { summary.skippedLocked += 1; continue }
                let node = try store.createDocument(titled: title(note.name), in: folderNode, at: folderNode.children.count)
                let body = placeImages(in: HTMLToMarkdown.convertNote(note.body, title: note.name),
                                       folder: node.containerURL, noteTitle: node.title, count: &summary.images)
                try store.write("# \(node.title)\n\n\(body)\n", to: node)
                var attrs: [FileAttributeKey: Any] = [:]
                if let c = note.created { attrs[.creationDate] = c }
                if let m = note.modified { attrs[.modificationDate] = m }
                try? FileManager.default.setAttributes(attrs, ofItemAtPath: node.fileURL.path)
                summary.notes += 1
            }
            for c in folder.children { try add(c, under: folderNode) }
        }

        defer { removeImageFolder() }
        for account in accounts { try add(account, under: target) }
        return summary
    }

    /// Moves the images a note links to (as file URLs in the temporary folder) next to
    /// its document and links them by name: `![IMG_2244](IMG_2244.jpg)`.
    private static func placeImages(in markdown: String, folder: URL, noteTitle: String, count: inout Int) -> String {
        let ns = markdown as NSString
        var result = markdown
        let matches = ImageRefs.regex.matches(in: markdown, range: NSRange(location: 0, length: ns.length))
        for m in matches.reversed() {
            guard let source = URL(string: ns.substring(with: m.range(at: 2))), source.isFileURL,
                  let temp = imageFolder, source.path.hasPrefix(temp.path) else { continue }
            let alt = ns.substring(with: m.range(at: 1))
            let base = ImageRefs.sanitizeName(alt.isEmpty || alt == "image" ? noteTitle : alt)
            let target = ImageRefs.uniqueURL(in: folder, name: base.isEmpty ? "image" : base, ext: source.pathExtension)
            let replacement: String
            if (try? FileManager.default.moveItem(at: source, to: target)) != nil {
                replacement = ImageRefs.markdown(for: target.lastPathComponent)
                count += 1
            } else {
                replacement = "*[image]*"
            }
            result = (result as NSString).replacingCharacters(in: m.range, with: replacement)
        }
        return result
    }

    private static func removeImageFolder() {
        if let imageFolder { try? FileManager.default.removeItem(at: imageFolder) }
        imageFolder = nil
    }

    private static func title(_ raw: String) -> String {
        let t = DocumentStore.sanitize(raw)
        return t.isEmpty ? "Untitled" : t
    }

    // MARK: Exporting

    private static let createScript = #"""
    ObjC.import('Foundation');
    function run(argv) {
      const html = $.NSString.stringWithContentsOfFileEncodingError($(argv[0]), $.NSUTF8StringEncoding, null).js;
      const N = Application('Notes');
      const note = N.Note({ body: html });
      N.defaultAccount().defaultFolder().notes.push(note);
      N.activate();
      try { N.show(note); } catch (e) {}
      return '';
    }
    """#

    /// Creates a note (in the default Notes folder) from HTML, images embedded as data URLs.
    static func createNote(html: String) throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("outliner-note-\(UUID().uuidString).html")
        try html.write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        _ = try runJXA(createScript, arguments: [file.path])
    }

    // MARK: osascript

    private static func runJXA(_ script: String, arguments: [String]) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-l", "JavaScript", "-e", script] + arguments
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        var errData = Data()
        let errReader = DispatchQueue(label: "notes.stderr")
        errReader.async { errData = err.fileHandleForReading.readDataToEndOfFile() }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        errReader.sync {}
        guard process.terminationStatus == 0 else {
            let message = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if message.contains("-1743") || message.localizedCaseInsensitiveContains("not authorized") {
                throw NotesImportError.notAuthorized
            }
            throw NotesImportError.scriptFailed(message.isEmpty ? "osascript exited with \(process.terminationStatus)" : message)
        }
        return data
    }
}
