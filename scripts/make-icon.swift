// Draws the app icon and writes Resources/AppIcon.icns (run via scripts/build-app.sh).
import AppKit

let out = CommandLine.arguments[1]
let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)
    let inset = s * 0.09
    let rect = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let bg = NSBezierPath(roundedRect: rect, xRadius: s * 0.19, yRadius: s * 0.19)
    NSGradient(starting: NSColor(calibratedRed: 0.25, green: 0.47, blue: 0.95, alpha: 1),
               ending: NSColor(calibratedRed: 0.13, green: 0.27, blue: 0.70, alpha: 1))!.draw(in: bg, angle: -90)
    NSColor.white.setFill()
    // Outline rows: bullet + bar, indented like a tree.
    let rows: [(CGFloat, CGFloat)] = [(0, 0.52), (1, 0.40), (1, 0.32), (0, 0.46), (1, 0.36)]
    let rowH = rect.height / 7.2
    for (i, (level, len)) in rows.enumerated() {
        let y = rect.maxY - rowH * (CGFloat(i) + 1.55)
        let x = rect.minX + rect.width * (0.16 + level * 0.13)
        let d = rowH * 0.42
        NSBezierPath(ovalIn: NSRect(x: x, y: y + (rowH * 0.5 - d) / 2, width: d, height: d)).fill()
        let bar = NSRect(x: x + d * 1.6, y: y + rowH * 0.1, width: rect.width * len, height: rowH * 0.3)
        NSColor.white.withAlphaComponent(level == 0 ? 1 : 0.8).setFill()
        NSBezierPath(roundedRect: bar, xRadius: bar.height / 2, yRadius: bar.height / 2).fill()
        NSColor.white.setFill()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    try! draw(base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try! draw(base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", out]
try! p.run()
p.waitUntilExit()
