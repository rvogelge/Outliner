import AppKit

// Build helper: `Outliner --export-manual <output folder> <manual source folder>`
// writes "Outliner Manual.pdf" and "Outliner Manual.html" (used by scripts/make-package.sh).
let arguments = CommandLine.arguments
if let i = arguments.firstIndex(of: "--export-manual"), arguments.count > i + 2 {
    let output = URL(fileURLWithPath: arguments[i + 1], isDirectory: true)
    let source = URL(fileURLWithPath: arguments[i + 2], isDirectory: true)
    do {
        try ManualExport.run(source: source, output: output)
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("Manual export failed: \(error.localizedDescription)\n".utf8))
        exit(1)
    }
}

let app = NSApplication.shared
// `Outliner --test-mind-map <empty folder>` (used by scripts/test-mindmap.sh).
if let i = arguments.firstIndex(of: "--test-mind-map"), arguments.count > i + 1 {
    app.setActivationPolicy(.accessory)
    MapSelfTest.run(in: URL(fileURLWithPath: arguments[i + 1], isDirectory: true))
}
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
