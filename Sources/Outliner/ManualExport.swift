import Foundation

/// Renders the bundled manual (main document + chapters) to PDF and HTML for the packages.
enum ManualExport {
    static func run(source: URL, output: URL) throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("outliner-manual-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: work) }
        try fm.copyItem(at: source, to: work)
        let store = DocumentStore(rootURL: work)
        guard let manual = store.root.children.first(where: { $0.title == "Outliner Manual" }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        try fm.createDirectory(at: output, withIntermediateDirectories: true)
        let pdf = output.appendingPathComponent("Outliner Manual.pdf")
        try? fm.removeItem(at: pdf)
        try Exporter.writePDF(manual, store: store, to: pdf)
        try Exporter.htmlPage(manual, store: store)
            .write(to: output.appendingPathComponent("Outliner Manual.html"), atomically: true, encoding: .utf8)
    }
}
