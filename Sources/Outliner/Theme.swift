import AppKit

extension Notification.Name {
    static let interfaceDesignChanged = Notification.Name("OutlinerInterfaceDesignChanged")
}

/// The two looks of the main window. Classic follows the standard macOS style;
/// Modern uses the colours of the app icon (sky blue, navy, cream) with raised,
/// rounded surfaces, so Outliner is easy to tell apart from other note apps.
enum InterfaceDesign: String, CaseIterable {
    case classic, modern

    var title: String {
        switch self {
        case .classic: return "Classic"
        case .modern: return "Modern"
        }
    }

    static var current: InterfaceDesign { Settings.interfaceDesign }
    static var isModern: Bool { current == .modern }
}

/// Colours and drawing helpers of the Modern design.
enum Theme {
    private static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light }
    }

    private static func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    // Brand colours (from the icon).
    static let navy = rgb(0x1E2442)
    static let sky = rgb(0xA8D5F5)
    static let cream = rgb(0xFFF7E8)

    /// Surface behind the document sheet.
    static let canvasTop = dynamic(light: rgb(0xB9DEF8), dark: rgb(0x1A2042))
    static let canvasBottom = dynamic(light: rgb(0x9CCDF2), dark: rgb(0x141933))
    /// Sidebar gradient.
    static let sidebarTop = dynamic(light: rgb(0xD7ECFC), dark: rgb(0x20284D))
    static let sidebarBottom = dynamic(light: rgb(0xBFE0F8), dark: rgb(0x181E3B))
    static let sidebarEdge = dynamic(light: rgb(0x1E2442, 0.14), dark: rgb(0x000000, 0.45))
    /// The document sheet.
    static let paper = dynamic(light: rgb(0xFFFCF5), dark: rgb(0x262D52))
    static let paperBorder = dynamic(light: rgb(0x1E2442, 0.12), dark: rgb(0xFFFFFF, 0.08))
    /// Selected rows: a raised pill.
    static let pillTop = dynamic(light: rgb(0x3A4A8C), dark: rgb(0x5D9BE0))
    static let pillBottom = dynamic(light: rgb(0x1E2442), dark: rgb(0x3770B8))
    static let pillInactiveTop = dynamic(light: rgb(0x1E2442, 0.18), dark: rgb(0xFFFFFF, 0.16))
    static let pillInactiveBottom = dynamic(light: rgb(0x1E2442, 0.24), dark: rgb(0xFFFFFF, 0.10))
    /// Icons and secondary text on the blue surfaces.
    static let ink = dynamic(light: rgb(0x1E2442), dark: rgb(0xEAF4FD))
    static let inkSecondary = dynamic(light: rgb(0x1E2442, 0.62), dark: rgb(0xEAF4FD, 0.62))
    static let accent = dynamic(light: rgb(0x2F5BB7), dark: rgb(0x8CC4F2))

    /// Draws a vertical gradient (top → bottom) in a flipped or unflipped view.
    static func fillGradient(_ rect: NSRect, top: NSColor, bottom: NSColor, flipped: Bool, path: NSBezierPath? = nil) {
        guard let gradient = NSGradient(starting: top, ending: bottom) else { return }
        let angle: CGFloat = flipped ? 90 : -90
        if let path { gradient.draw(in: path, angle: angle) } else { gradient.draw(in: rect, angle: angle) }
    }
}

/// Background that paints a gradient in the Modern design and nothing in Classic.
final class ThemedBackgroundView: NSView {
    enum Kind { case sidebar, canvas }
    let kind: Kind

    init(kind: Kind) {
        self.kind = kind
        super.init(frame: .zero)
        NotificationCenter.default.addObserver(self, selector: #selector(designChanged),
                                               name: .interfaceDesignChanged, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func designChanged() { needsDisplay = true }

    override var isOpaque: Bool { InterfaceDesign.isModern }

    override func draw(_ dirtyRect: NSRect) {
        guard InterfaceDesign.isModern else { return }
        switch kind {
        case .sidebar:
            Theme.fillGradient(bounds, top: Theme.sidebarTop, bottom: Theme.sidebarBottom, flipped: isFlipped)
            Theme.sidebarEdge.setFill()
            NSRect(x: bounds.maxX - 1, y: bounds.minY, width: 1, height: bounds.height).fill()
        case .canvas:
            Theme.fillGradient(bounds, top: Theme.canvasTop, bottom: Theme.canvasBottom, flipped: isFlipped)
        }
    }
}

/// Row view for the sidebar lists: the system highlight in Classic, a raised
/// rounded pill (gradient, top shine, soft shadow) in Modern.
///
/// Current macOS draws the source-list highlight in the table itself, so in
/// Modern the table's highlight is off (see `applyInterfaceDesign`) and the
/// row paints the pill from the table's selection.
final class ThemedRowView: NSTableRowView {
    private var table: NSTableView? { superview as? NSTableView }

    private var themedSelected: Bool {
        guard let table else { return isSelected }
        let row = table.row(for: self)
        return row >= 0 && table.isRowSelected(row)
    }

    private var themedEmphasized: Bool {
        guard let table, let window = table.window else { return isEmphasized }
        return window.isKeyWindow && window.firstResponder === table
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle {
        guard InterfaceDesign.isModern else { return super.interiorBackgroundStyle }
        return themedSelected && themedEmphasized ? .emphasized : .normal
    }

    /// Updates the cells' text and icon colours to the selection and design.
    func syncDesign() {
        let style = interiorBackgroundStyle
        for case let control as NSControl in subviews where control.cell?.backgroundStyle != style {
            control.cell?.backgroundStyle = style   // the disclosure triangle
        }
        for i in 0..<numberOfColumns {
            guard let cell = view(atColumn: i) as? NSTableCellView else { continue }
            if cell.backgroundStyle != style { cell.backgroundStyle = style }
            (cell as? ThemedCellView)?.updateTint()
        }
        needsDisplay = true
    }

    override func viewWillDraw() {
        super.viewWillDraw()
        if InterfaceDesign.isModern { syncDesign() }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard InterfaceDesign.isModern, themedSelected else { return }
        drawPill(emphasized: themedEmphasized)
    }

    private func drawPill(emphasized isEmphasized: Bool) {
        let rect = bounds.insetBy(dx: 8, dy: 1.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        NSGraphicsContext.saveGraphicsState()
        if isEmphasized {
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
            shadow.shadowOffset = NSSize(width: 0, height: isFlipped ? 1.5 : -1.5)
            shadow.shadowBlurRadius = 3
            shadow.set()
            Theme.pillBottom.setFill()
            path.fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        Theme.fillGradient(rect, top: isEmphasized ? Theme.pillTop : Theme.pillInactiveTop,
                           bottom: isEmphasized ? Theme.pillBottom : Theme.pillInactiveBottom,
                           flipped: isFlipped, path: path)
        if isEmphasized {
            // Shine on the upper half.
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            let shineHeight = rect.height * 0.5
            let shine = NSRect(x: rect.minX, y: isFlipped ? rect.minY : rect.maxY - shineHeight,
                               width: rect.width, height: shineHeight)
            Theme.fillGradient(shine, top: NSColor.white.withAlphaComponent(0.22),
                               bottom: NSColor.white.withAlphaComponent(0.0), flipped: isFlipped)
            NSGraphicsContext.restoreGraphicsState()
        }
    }
}

/// Table cell whose icon tint follows the design and turns light on a themedSelected row.
final class ThemedCellView: NSTableCellView {
    var normalTint: NSColor = .secondaryLabelColor
    var modernTint: NSColor = Theme.inkSecondary

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { updateTint() }
    }

    override func viewWillDraw() {
        super.viewWillDraw()
        updateTint()
    }

    func updateTint() {
        let tint: NSColor
        if backgroundStyle == .emphasized {
            tint = .alternateSelectedControlTextColor
        } else {
            tint = InterfaceDesign.isModern ? modernTint : normalTint
        }
        if imageView?.contentTintColor != tint { imageView?.contentTintColor = tint }
    }
}

/// Holds the editor. Modern: a rounded sheet with a border and a soft shadow;
/// Classic: a plain, square container.
final class CardView: NSView {
    /// Put the content in here; it is clipped to the rounded corners.
    let content = NSView()
    private let radius: CGFloat = 14

    var isRaised = false { didSet { updateLayers() } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        content.wantsLayer = true
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        updateLayers()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        updateShadowPath()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateLayers()
    }

    private func updateLayers() {
        guard let layer, let contentLayer = content.layer else { return }
        layer.masksToBounds = false
        contentLayer.masksToBounds = isRaised
        contentLayer.cornerRadius = isRaised ? radius : 0
        contentLayer.cornerCurve = .continuous
        var border = CGColor.clear
        effectiveAppearance.performAsCurrentDrawingAppearance { border = Theme.paperBorder.cgColor }
        contentLayer.borderWidth = isRaised ? 1 : 0
        contentLayer.borderColor = border
        layer.shadowColor = NSColor.black.cgColor
        layer.shadowOpacity = isRaised ? 0.22 : 0
        layer.shadowRadius = 10
        layer.shadowOffset = CGSize(width: 0, height: -3)
        updateShadowPath()
    }

    private func updateShadowPath() {
        layer?.shadowPath = isRaised ? CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil) : nil
    }
}

extension NSTableView {
    /// Switches the selection drawing to the design and redraws the rows.
    /// Call it again when the selection or focus changes.
    func applyInterfaceDesign() {
        let style: NSTableView.SelectionHighlightStyle = InterfaceDesign.isModern ? .none : .sourceList
        if selectionHighlightStyle != style { selectionHighlightStyle = style }
        enumerateAvailableRowViews { rowView, _ in
            if let themed = rowView as? ThemedRowView { themed.syncDesign() } else { rowView.needsDisplay = true }
        }
    }
}
