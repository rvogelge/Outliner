import AppKit

extension Notification.Name {
    static let rootFolderChanged = Notification.Name("OutlinerRootFolderChanged")
}

enum Settings {
    private static let defaults = UserDefaults.standard

    static var rootURL: URL {
        get {
            if let path = defaults.string(forKey: "RootFolderPath") {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
            return FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Documents/Outliner", isDirectory: true)
        }
        set {
            defaults.set(newValue.path, forKey: "RootFolderPath")
            defaults.removeObject(forKey: expandedKey)
            defaults.removeObject(forKey: selectedKey)
            defaults.removeObject(forKey: openWindowsKey)
            NotificationCenter.default.post(name: .rootFolderChanged, object: nil)
        }
    }

    private static let expandedKey = "ExpandedPaths"
    static var expandedPaths: Set<String> {
        get { Set(defaults.stringArray(forKey: expandedKey) ?? []) }
        set { defaults.set(Array(newValue), forKey: expandedKey) }
    }

    static var askForImageName: Bool {
        get { defaults.object(forKey: "AskForImageName") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "AskForImageName") }
    }

    static var interfaceDesign: InterfaceDesign {
        get { InterfaceDesign(rawValue: defaults.string(forKey: "InterfaceDesign") ?? "") ?? .classic }
        set {
            defaults.set(newValue.rawValue, forKey: "InterfaceDesign")
            NotificationCenter.default.post(name: .interfaceDesignChanged, object: nil)
        }
    }

    /// Root folders that already received the bundled manual (so a deleted manual stays deleted).
    static func manualInstalled(in root: URL) -> Bool {
        (defaults.stringArray(forKey: "ManualInstalledRoots") ?? []).contains(root.standardizedFileURL.path)
    }

    static func setManualInstalled(in root: URL) {
        var roots = defaults.stringArray(forKey: "ManualInstalledRoots") ?? []
        if !roots.contains(root.standardizedFileURL.path) { roots.append(root.standardizedFileURL.path) }
        defaults.set(roots, forKey: "ManualInstalledRoots")
    }

    private static let openWindowsKey = "OpenWindowPaths"
    /// Documents open in separate windows (path components), reopened at launch.
    static var openWindowPaths: [[String]] {
        get { (defaults.array(forKey: openWindowsKey) as? [[String]]) ?? [] }
        set { defaults.set(newValue, forKey: openWindowsKey) }
    }

    private static let selectedKey = "LastSelectedPath"
    static var lastSelectedPath: [String]? {
        get { defaults.stringArray(forKey: selectedKey) }
        set { defaults.set(newValue, forKey: selectedKey) }
    }
}

/// Settings window: choose the root folder.
final class SettingsWindowController: NSWindowController {
    private let pathControl = NSPathControl()

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 190),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Settings"
        super.init(window: window)

        let label = NSTextField(labelWithString: "Root folder:")
        label.alignment = .right
        pathControl.pathStyle = .standard
        pathControl.url = Settings.rootURL
        pathControl.isEditable = false
        pathControl.backgroundColor = .clear
        pathControl.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let choose = NSButton(title: "Choose…", target: self, action: #selector(chooseFolder(_:)))
        let reveal = NSButton(title: "Show in Finder", target: self, action: #selector(reveal(_:)))
        let hint = NSTextField(wrappingLabelWithString:
            "Every document is a .md file named after its title. Child documents live in a folder with the same name as their parent.")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor

        let row = NSStackView(views: [label, pathControl, choose])
        row.spacing = 8
        let buttons = NSStackView(views: [NSView(), reveal])
        let askName = NSButton(checkboxWithTitle: "Ask for a name when adding an image",
                               target: self, action: #selector(toggleAskName(_:)))
        askName.state = Settings.askForImageName ? .on : .off

        let designLabel = NSTextField(labelWithString: "Design:")
        // Radio buttons with the same action in one stack form a group.
        let radios = InterfaceDesign.allCases.enumerated().map { index, design in
            let radio = NSButton(radioButtonWithTitle: design.title, target: self, action: #selector(designChanged(_:)))
            radio.tag = index
            radio.state = design == Settings.interfaceDesign ? .on : .off
            return radio
        }
        let designHint = NSTextField(wrappingLabelWithString:
            "Classic follows the standard macOS look. Modern uses the colours of the app icon, with raised, rounded surfaces.")
        designHint.font = .systemFont(ofSize: 11)
        designHint.textColor = .secondaryLabelColor
        let designRow = NSStackView(views: [designLabel] + radios)
        designRow.spacing = 12

        let stack = NSStackView(views: [row, hint, askName, designRow, designHint, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            hint.widthAnchor.constraint(equalTo: row.widthAnchor),
            designHint.widthAnchor.constraint(equalTo: row.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: row.widthAnchor),
            content.widthAnchor.constraint(equalToConstant: 520),
        ])
        window.contentView = content
        window.center()
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func chooseFolder(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose the folder that holds your outline."
        panel.directoryURL = Settings.rootURL
        guard let window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Settings.rootURL = url
            self?.pathControl.url = url
        }
    }

    @objc private func designChanged(_ sender: NSButton) {
        guard InterfaceDesign.allCases.indices.contains(sender.tag) else { return }
        Settings.interfaceDesign = InterfaceDesign.allCases[sender.tag]
    }

    @objc private func toggleAskName(_ sender: NSButton) {
        Settings.askForImageName = sender.state == .on
    }

    @objc private func reveal(_ sender: Any?) {
        NSWorkspace.shared.activateFileViewerSelecting([Settings.rootURL])
    }
}
