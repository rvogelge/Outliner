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
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
