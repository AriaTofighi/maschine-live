import AppKit
import PanelKit
import UniformTypeIdentifiers

/// What plays behind "Waiting for Live" on both displays: nothing, the bundled animation, or an image or GIF
/// the user picked. A picked file is copied into Application Support, so moving the original doesn't lose it.
extension Host {
    private static let backgroundKey = "WaitingBackground"
    static let backgroundFolder = URL.applicationSupportDirectory.appendingPathComponent("MK3Live/Backgrounds")

    private enum BackgroundTag: Int { case none, animation, file }

    /// The saved choice, or the bundled animation when nothing (or a missing file) is saved.
    static func savedWaitingBackground(_ defaults: UserDefaults = .standard) -> WaitingAnimation.Background {
        guard let value = defaults.string(forKey: backgroundKey) else { return .animation }
        if value == "none" { return .none }
        if value.hasPrefix("file:") {
            let url = URL(fileURLWithPath: String(value.dropFirst(5)))
            return FileManager.default.fileExists(atPath: url.path) ? .file(url) : .animation
        }
        return .animation
    }

    /// The last picked file, kept as a choice even while another background is in use.
    private var customBackground: URL? {
        guard let path = UserDefaults.standard.string(forKey: Self.backgroundKey + ".file"),
              FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }

    func restoreWaitingBackground() {
        WaitingAnimation.background = Self.savedWaitingBackground()
    }

    /// View › Waiting Screen Background, also opened by right-clicking either on-screen display.
    func waitingBackgroundMenu() -> NSMenu {
        let menu = NSMenu(title: "Waiting Screen Background")
        menu.delegate = self
        menuNeedsUpdate(menu)
        return menu
    }

    func fillWaitingBackgroundMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        func entry(_ title: String, _ tag: BackgroundTag) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: #selector(chooseWaitingBackground(_:)), keyEquivalent: "")
            item.target = self
            item.tag = tag.rawValue
            return item
        }
        let current = WaitingAnimation.background
        let none = entry("None", .none), animation = entry("Default Animation", .animation)
        none.state = current == .none ? .on : .off
        animation.state = current == .animation ? .on : .off
        menu.addItem(none)
        menu.addItem(animation)
        if let custom = customBackground {
            let file = entry(custom.lastPathComponent, .file)
            file.state = current == .file(custom) ? .on : .off
            menu.addItem(file)
        }
        menu.addItem(.separator())
        let choose = NSMenuItem(title: "Choose Image or GIF…", action: #selector(chooseWaitingBackgroundFile),
                                keyEquivalent: "")
        choose.target = self
        menu.addItem(choose)
    }

    @objc func chooseWaitingBackground(_ item: NSMenuItem) {
        guard let tag = BackgroundTag(rawValue: item.tag) else { return }
        switch tag {
        case .none: setWaitingBackground(.none)
        case .animation: setWaitingBackground(.animation)
        case .file: if let custom = customBackground { setWaitingBackground(.file(custom)) }
        }
    }

    @objc func chooseWaitingBackgroundFile() {
        let panel = NSOpenPanel()
        panel.title = "Waiting Screen Background"
        panel.message = "Choose an image or GIF to show behind “Waiting for Live”."
        panel.prompt = "Use"
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        let finish = { [weak self] (response: NSApplication.ModalResponse) in
            guard response == .OK, let picked = panel.url, let self else { return }
            do {
                let copy = try Self.importBackground(picked)
                guard WaitingAnimation.decode(.file(copy)) != nil else {
                    try? FileManager.default.removeItem(at: copy)
                    self.showBackgroundError("“\(picked.lastPathComponent)” couldn’t be read as an image.")
                    return
                }
                UserDefaults.standard.set(copy.path, forKey: Self.backgroundKey + ".file")
                self.setWaitingBackground(.file(copy))
            } catch {
                self.showBackgroundError(error.localizedDescription)
            }
        }
        if let window, window.isVisible { panel.beginSheetModal(for: window, completionHandler: finish) }
        else { finish(panel.runModal()) }
    }

    /// Copies the picked file next to the app's other data, replacing the previous pick.
    static func importBackground(_ source: URL) throws -> URL {
        let files = FileManager.default
        try files.createDirectory(at: backgroundFolder, withIntermediateDirectories: true)
        for old in (try? files.contentsOfDirectory(at: backgroundFolder, includingPropertiesForKeys: nil)) ?? [] {
            try? files.removeItem(at: old)
        }
        let target = backgroundFolder.appendingPathComponent(source.lastPathComponent)
        try files.copyItem(at: source, to: target)
        return target
    }

    func setWaitingBackground(_ background: WaitingAnimation.Background) {
        let value: String
        switch background {
        case .none: value = "none"
        case .animation: value = "animation"
        case let .file(url): value = "file:" + url.path
        }
        UserDefaults.standard.set(value, forKey: Self.backgroundKey)
        WaitingAnimation.background = background
        // The faces keep their frame numbers, so force a redraw rather than wait for a frame change.
        submittedFaces = [nil, nil]
        renderPanels(continuous: true)
    }

    private func showBackgroundError(_ text: String) {
        let alert = NSAlert()
        alert.messageText = "Couldn’t use that background"
        alert.informativeText = text
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }
}

extension Host: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu.title == "Waiting Screen Background" { fillWaitingBackgroundMenu(menu) }
    }
}
