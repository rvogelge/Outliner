import AppKit
import UniformTypeIdentifiers

extension NSAttributedString.Key {
    /// Marks a Markdown image reference; the value is an `InlineImage`.
    static let outlinerImage = NSAttributedString.Key("OutlinerInlineImage")
    /// Marks a clickable link; the value is the resolved `URL`.
    static let outlinerLink = NSAttributedString.Key("OutlinerLink")
}

/// An image shown below its Markdown line in the editor.
final class InlineImage: NSObject {
    let image: NSImage
    let size: NSSize
    init(image: NSImage, size: NSSize) {
        self.image = image
        self.size = size
    }
}

/// Where an image to insert comes from.
enum ImageSource {
    case file(URL)
    case data(Data, fileExtension: String)
    case promise(NSFilePromiseReceiver)
}

enum ImageRefs {
    /// `![alt](path)` – group 1 alt, group 2 path.
    static let regex = try! NSRegularExpression(pattern: #"!\[([^\]\n]*)\]\(([^)\s]+)\)"#)

    /// Image file names (decoded) that live next to the document, e.g. `photo 1.png`.
    static func localFiles(in text: String) -> [String] {
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap {
            localName(ns.substring(with: $0.range(at: 2)))
        }
    }

    /// The decoded file name if the link points to a file in the same folder.
    static func localName(_ link: String) -> String? {
        guard !link.contains(":"), !link.hasPrefix("/") else { return nil }
        let decoded = link.removingPercentEncoding ?? link
        return decoded.contains("/") ? nil : decoded
    }

    static func encode(_ name: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "()[] ")
        return name.addingPercentEncoding(withAllowedCharacters: allowed) ?? name
    }

    static func markdown(for fileName: String) -> String {
        let alt = (fileName as NSString).deletingPathExtension
            .replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]", with: "")
        return "![\(alt)](\(encode(fileName)))"
    }

    /// Replaces links to `old` with links to `new` (file names) in Markdown text.
    static func renaming(_ old: String, to new: String, in text: String) -> String {
        let ns = text as NSString
        var result = text
        for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
            guard localName(ns.substring(with: m.range(at: 2))) == old else { continue }
            let r = Range(m.range(at: 2), in: result)!
            result.replaceSubrange(r, with: encode(new))
        }
        return result
    }

    static func sanitizeName(_ raw: String) -> String {
        DocumentStore.sanitize(raw).replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
    }

    /// `dir/name.ext`, or `dir/name 2.ext` … if that is taken.
    static func uniqueURL(in dir: URL, name: String, ext: String) -> URL {
        let fm = FileManager.default
        var candidate = dir.appendingPathComponent(name).appendingPathExtension(ext)
        var i = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(name) \(i)").appendingPathExtension(ext)
            i += 1
        }
        return candidate
    }

    static func isImageFile(_ url: URL) -> Bool {
        (UTType(filenameExtension: url.pathExtension)?.conforms(to: .image)) ?? false
    }

    // MARK: Pasteboard

    static func sources(from pb: NSPasteboard, preferText: Bool) -> [ImageSource] {
        let fileOptions: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true,
            .urlReadingContentsConformToTypes: [UTType.image.identifier],
        ]
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: fileOptions) as? [URL], !urls.isEmpty {
            return urls.map { .file($0) }
        }
        if let promises = pb.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver] {
            let images = promises.filter { p in
                p.fileTypes.contains { UTType($0)?.conforms(to: .image) == true }
            }
            if !images.isEmpty { return images.map { .promise($0) } }
        }
        // Copied text with an embedded picture stays text when pasting.
        if preferText, pb.string(forType: .string) != nil { return [] }
        if let png = pb.data(forType: .png) { return [.data(png, fileExtension: "png")] }
        if let tiff = pb.data(forType: .tiff), let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            return [.data(png, fileExtension: "png")]
        }
        return []
    }
}

/// Small cache so restyling on every keystroke does not reload image files.
final class ImageCache {
    static let shared = ImageCache()
    private let cache = NSCache<NSString, NSImage>()

    func image(at url: URL) -> NSImage? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let date = attrs[.modificationDate] as? Date else { return nil }
        let key = "\(url.path)|\(date.timeIntervalSince1970)" as NSString
        if let img = cache.object(forKey: key) { return img }
        guard let img = NSImage(contentsOf: url) else { return nil }
        cache.setObject(img, forKey: key)
        return img
    }
}
