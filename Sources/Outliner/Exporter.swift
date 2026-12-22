import AppKit
import UniformTypeIdentifiers

/// Turns a document (with its sub-documents) into clipboard / mail content.
enum Exporter {
    static let nodePasteboardType = NSPasteboard.PasteboardType("local.outliner.document")

    struct Doc {
        let node: OutlineNode
        let depth: Int
        let text: String
    }

    /// The node and all descendants, depth-first, with their text.
    static func docs(_ node: OutlineNode, store: DocumentStore, depth: Int = 0) -> [Doc] {
        let text = node.hasFile ? store.read(node) : "# \(node.title)\n"
        return [Doc(node: node, depth: depth, text: text)]
            + node.children.flatMap { docs($0, store: store, depth: depth + 1) }
    }

    /// Sub-documents become deeper headings: "# Child" → "## Child" (and so on).
    static func shiftHeadings(_ text: String, by depth: Int) -> String {
        guard depth > 0 else { return text }
        var inCode = false
        return text.components(separatedBy: "\n").map { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") || t.hasPrefix("~~~") { inCode.toggle(); return line }
            guard !inCode, line.hasPrefix("#") else { return line }
            let hashes = line.prefix { $0 == "#" }.count
            guard hashes <= 6, line.dropFirst(hashes).first == " " else { return line }
            return String(repeating: "#", count: min(6, hashes + depth)) + line.dropFirst(hashes)
        }.joined(separator: "\n")
    }

    static func markdown(_ node: OutlineNode, store: DocumentStore) -> String {
        docs(node, store: store).map {
            shiftHeadings($0.text.trimmingCharacters(in: .whitespacesAndNewlines), by: $0.depth)
        }.joined(separator: "\n\n")
    }

    static func htmlBody(_ node: OutlineNode, store: DocumentStore) -> String {
        docs(node, store: store).map {
            MarkdownToHTML.render(shiftHeadings($0.text, by: $0.depth), imageBase: $0.node.containerURL)
        }.joined(separator: "\n")
    }

    static func htmlPage(_ node: OutlineNode, store: DocumentStore) -> String {
        MarkdownToHTML.page(body: htmlBody(node, store: store), title: node.title)
    }

    /// HTML for a new Apple Notes note: the images embedded as data URLs,
    /// which Notes turns into attachments at their place in the text.
    static func notesHTML(_ node: OutlineNode, store: DocumentStore) -> String {
        let html = htmlBody(node, store: store)
        let rx = try! NSRegularExpression(pattern: #"<img src="(file:[^"]+)""#)
        let ns = html as NSString
        var result = html
        for m in rx.matches(in: html, range: NSRange(location: 0, length: ns.length)).reversed() {
            let src = ns.substring(with: m.range(at: 1)).replacingOccurrences(of: "&amp;", with: "&")
            guard let url = URL(string: src), let data = try? Data(contentsOf: url) else { continue }
            let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "image/png"
            let replacement = "<img src=\"data:\(mime);base64,\(data.base64EncodedString())\""
            result = (result as NSString).replacingCharacters(in: m.range, with: replacement)
        }
        return result
    }

    static func attributed(_ node: OutlineNode, store: DocumentStore) -> NSAttributedString {
        let data = Data(htmlPage(node, store: store).utf8)
        let options: [NSAttributedString.DocumentReadingOptionKey: Any] = [
            .documentType: NSAttributedString.DocumentType.html,
            .characterEncoding: String.Encoding.utf8.rawValue,
            .baseURL: node.containerURL,
        ]
        return (try? NSAttributedString(data: data, options: options, documentAttributes: nil))
            ?? NSAttributedString(string: markdown(node, store: store))
    }

    /// Rich text with the images embedded and scaled to `maxImageWidth`.
    static func richText(_ node: OutlineNode, store: DocumentStore, maxImageWidth: CGFloat = 520) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: attributed(node, store: store))
        result.enumerateAttribute(.attachment, in: NSRange(location: 0, length: result.length)) { value, _, _ in
            guard let attachment = value as? NSTextAttachment,
                  let data = attachment.fileWrapper?.regularFileContents ?? attachment.contents,
                  let image = NSImage(data: data), image.size.width > 0 else { return }
            let width = min(image.size.width, maxImageWidth)
            attachment.bounds = NSRect(x: 0, y: 0, width: width, height: image.size.height * width / image.size.width)
        }
        return result
    }

    /// Plain text (Markdown) without image references, for targets that take images separately.
    static func plainTextWithoutImages(_ node: OutlineNode, store: DocumentStore) -> String {
        let md = markdown(node, store: store)
        let ns = md as NSString
        var out = ImageRefs.regex.stringByReplacingMatches(in: md, range: NSRange(location: 0, length: ns.length), withTemplate: "")
        while out.contains("\n\n\n") { out = out.replacingOccurrences(of: "\n\n\n", with: "\n\n") }
        return out
    }

    /// Renders the document (with images) to a paginated A4 PDF in a temporary folder.
    static func pdf(_ node: OutlineNode, store: DocumentStore) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("outliner-share-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(node.title).appendingPathExtension("pdf")
        try writePDF(node, store: store, to: url)
        return url
    }

    static func writePDF(_ node: OutlineNode, store: DocumentStore, to url: URL) throws {
        let paper = NSSize(width: 595, height: 842)
        let margin: CGFloat = 50
        let width = paper.width - 2 * margin
        let text = richText(node, store: store, maxImageWidth: width - 10)

        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 100))
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        view.textContainerInset = .zero
        view.textStorage?.setAttributedString(text)
        view.layoutManager?.ensureLayout(for: view.textContainer!)
        view.sizeToFit()

        let info = NSPrintInfo(dictionary: [.jobSavingURL: url])
        info.jobDisposition = .save
        info.paperSize = paper
        info.topMargin = margin; info.bottomMargin = margin
        info.leftMargin = margin; info.rightMargin = margin
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isVerticallyCentered = false
        info.isHorizontallyCentered = false
        let op = NSPrintOperation(view: view, printInfo: info)
        op.showsPrintPanel = false
        op.showsProgressPanel = false
        guard op.run(), FileManager.default.fileExists(atPath: url.path) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    /// .md files of the node and its descendants.
    static func documentFiles(_ node: OutlineNode, store: DocumentStore) -> [URL] {
        docs(node, store: store).map(\.node).filter(\.hasFile).map(\.fileURL)
    }

    /// Image files referenced by the node and its descendants.
    static func imageFiles(_ node: OutlineNode, store: DocumentStore) -> [URL] {
        var seen = Set<URL>()
        return docs(node, store: store).flatMap { doc in
            ImageRefs.localFiles(in: doc.text).map { doc.node.containerURL.appendingPathComponent($0) }
        }.filter { FileManager.default.fileExists(atPath: $0.path) && seen.insert($0).inserted }
    }

    /// Puts the document on the pasteboard as Markdown text, rich text, HTML,
    /// an Outliner reference (for pasting as a document) and the file itself.
    static func copy(_ node: OutlineNode, store: DocumentStore, to pb: NSPasteboard = .general) {
        let item = NSPasteboardItem()
        item.setString(markdown(node, store: store), forType: .string)
        item.setString(htmlPage(node, store: store), forType: .html)
        let rich = attributed(node, store: store)
        if let rtf = rich.rtf(from: NSRange(location: 0, length: rich.length), documentAttributes: [:]) {
            item.setData(rtf, forType: .rtf)
        }
        item.setString(node.fileURL.path, forType: nodePasteboardType)
        if node.hasFile { item.setString(node.fileURL.absoluteString, forType: .fileURL) }
        var items = [item]
        if node.hasFolder, node.hasFile {
            let folder = NSPasteboardItem()
            folder.setString(node.childrenFolderURL.absoluteString, forType: .fileURL)
            items.append(folder)
        }
        pb.clearContents()
        pb.writeObjects(items)
    }
}
