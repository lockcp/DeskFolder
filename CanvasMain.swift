import AppKit
import ServiceManagement

private final class DesktopSurface: NSPanel {
    override var canBecomeMain: Bool { false }
    override var canBecomeKey: Bool { true }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        // The list frame has already been clamped to the workspace.
        frameRect
    }
}

@main
final class CanvasMain: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate, NSDraggingDestination {
    private let prefs = UserDefaults.standard
    private var bar: NSStatusItem!
    private var surface: DesktopSurface?
    private var canvas: CanvasView?
    private var adjustingSurface = false
    private var settings: NSWindow?
    private var folder: URL?
    private var hidden = false
    private let pathLabel = NSTextField(labelWithString: "")
    private let visibility = NSButton(title: "显示桌面", target: nil, action: nil)
    private let openButton = NSButton(title: "在访达中打开", target: nil, action: nil)
    private let login = NSButton(checkboxWithTitle: "登录时启动", target: nil, action: nil)
    private var appName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "文件夹桌面"
    }

    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = CanvasMain()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesMenu = NSMenu(title: "系统服务")
        NSApp.registerServicesMenuSendTypes(CanvasView.serviceTypes, returnTypes: [])
        bar = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        bar.menu = menu
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(trashFailed(_:)),
            name: Notification.Name("CanvasTrashFailed"), object: nil)
        hidden = prefs.bool(forKey: "CanvasHidden")
        if let path = prefs.string(forKey: "CanvasFolder"), validFolder(path) {
            folder = URL(fileURLWithPath: path, isDirectory: true)
        }
        refreshSurface()
        if folder == nil { showSettings() }
    }

    @objc private func trashFailed(_ note: Notification) {
        guard let message = note.userInfo?["message"] as? String else { return }
        canvas?.showFileMessage(message)
    }

    private func validFolder(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &directory)
            && directory.boolValue && FileManager.default.isReadableFile(atPath: path)
    }

    @objc private func screenChanged() {
        if surface == nil { refreshSurface(); return }
        updateSurfaceFrame()
    }

    private func updateSurfaceFrame() {
        guard !adjustingSurface, let panel = surface, let view = canvas,
              let workspace = NSScreen.screens.first?.visibleFrame else { return }
        adjustingSurface = true
        defer { adjustingSurface = false }

        // The panel alone owns screen placement. Its content always draws at (0, 0).
        view.workspaceSize = workspace.size
        let frame: NSRect
        if view.isListMode {
            frame = CanvasView.windowRect(for: view.interactiveListFrame, in: workspace)
        } else {
            frame = workspace
        }
        guard !frame.isEmpty, panel.frame != frame else { return }
        panel.setFrame(frame, display: false, animate: false)
        view.needsDisplay = true
        panel.invalidateCursorRects(for: view)
    }

    private func refreshSurface() {
        if let folder, !hidden, let screen = NSScreen.screens.first {
            if surface == nil {
                let frame = screen.visibleFrame
                let panel = DesktopSurface(contentRect: frame, styleMask: [.borderless],
                                           backing: .buffered, defer: false, screen: screen)
                panel.isOpaque = false
                panel.backgroundColor = .clear
                panel.hasShadow = false
                panel.hidesOnDeactivate = false
                panel.isFloatingPanel = false
                panel.isMovable = false
                panel.isReleasedWhenClosed = false
                panel.isExcludedFromWindowsMenu = true
                panel.ignoresMouseEvents = false
                panel.level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
                panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
                let view = CanvasView(frame: NSRect(origin: .zero, size: frame.size))
                view.workspaceSize = frame.size
                panel.delegate = self
                panel.contentView = view
                panel.registerForDraggedTypes([.fileURL, NSPasteboard.PasteboardType("NSFilenamesPboardType")])
                surface = panel
                canvas = view
                view.onInteractionFrameChange = { [weak self] in self?.updateSurfaceFrame() }
            }
            canvas?.setFolder(folder)
            updateSurfaceFrame()
            surface?.orderFrontRegardless()
        } else {
            surface?.orderOut(nil)
        }
        updateControls()
    }

    private func updateControls() {
        let shown = !hidden && folder != nil
        let image = NSImage(systemSymbolName: shown ? "desktopcomputer" : "rectangle.dashed", accessibilityDescription: appName)
        image?.isTemplate = true
        bar.button?.image = image
        bar.button?.toolTip = appName + " · " + (shown ? "已显示" : "已隐藏")
        pathLabel.stringValue = folder.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "请选择要显示在桌面上的文件夹"
        pathLabel.toolTip = folder?.path
        openButton.isEnabled = folder != nil
        visibility.title = shown ? "隐藏桌面" : "显示桌面"
        visibility.isEnabled = folder != nil
        if #available(macOS 13.0, *) {
            let status = SMAppService.mainApp.status
            login.state = status == .enabled || status == .requiresApproval ? .on : .off
            login.title = status == .requiresApproval ? "登录时启动（等待系统批准）" : "登录时启动"
        } else { login.isHidden = true }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func entry(_ title: String, _ action: Selector?, _ symbol: String, _ enabled: Bool = true, _ key: String = "") {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.isEnabled = enabled && action != nil
            menu.addItem(item)
        }
        entry(folder.map { String($0.lastPathComponent.prefix(36)) } ?? "未选择文件夹", nil, "folder")
        menu.addItem(.separator())
        entry(hidden ? "显示桌面" : "隐藏桌面", #selector(toggle), hidden ? "eye" : "eye.slash", folder != nil)
        entry("选择文件夹…", #selector(choose), "folder.badge.plus")
        entry("在访达中打开", #selector(open), "arrow.up.forward.square", folder != nil)
        menu.addItem(.separator())
        let list = canvas?.isListMode == true
        entry("图标视图", #selector(showIcons), "square.grid.2x2", canvas != nil, "1")
        menu.items.last?.state = list ? .off : .on
        entry("列表视图", #selector(showList), "list.bullet", canvas != nil, "2")
        menu.items.last?.state = list ? .on : .off
        if list {
            entry("不透明背景", #selector(toggleListBackground), "rectangle.fill")
            menu.items.last?.state = canvas?.hasOpaqueListBackground == true ? .on : .off
        }
        menu.addItem(.separator())
        entry("设置…", #selector(showSettings), "gearshape", true, ",")
        entry("退出" + appName, #selector(quit), "power", true, "q")
    }

    @objc private func showIcons() {
        if let canvas, canvas.isListMode { canvas.toggleListMode() }
    }

    @objc private func toggleListBackground() {
        canvas?.toggleListBackground()
    }

    @objc private func showList() {
        if let canvas, !canvas.isListMode { canvas.toggleListMode() }
    }

    @objc private func open() {
        guard let folder else { return }
        NSWorkspace.shared.open(folder)
    }

    @objc private func toggle() {
        guard folder != nil else { showSettings(); return }
        hidden.toggle()
        prefs.set(hidden, forKey: "CanvasHidden")
        refreshSurface()
    }

    @objc private func choose() {
        NSApp.activate(ignoringOtherApps: true)
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.allowsMultipleSelection = false
        picker.canCreateDirectories = true
        picker.prompt = "选择"
        picker.directoryURL = folder
        guard picker.runModal() == .OK, let choice = picker.url else { return }
        guard validFolder(choice.path) else { alert("无法读取所选文件夹，请检查访问权限。"); return }
        folder = choice
        hidden = false
        prefs.set(choice.path, forKey: "CanvasFolder")
        prefs.set(false, forKey: "CanvasHidden")
        refreshSurface()
    }

    @objc private func setLogin() {
        guard #available(macOS 13.0, *) else { return }
        do {
            let service = SMAppService.mainApp
            if login.state == .on {
                try service.register()
                if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            } else { try service.unregister() }
        } catch { alert("登录项设置失败。\n" + error.localizedDescription) }
        updateControls()
    }

    private func alert(_ text: String) {
        let alert = NSAlert()
        alert.messageText = appName
        alert.informativeText = text
        alert.runModal()
    }

    @objc private func showSettings() {
        if settings == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 444, height: 226),
                                  styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            window.title = appName + " " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")
            window.isReleasedWhenClosed = false
            let title = NSTextField(labelWithString: "桌面文件夹")
            title.font = .systemFont(ofSize: 17, weight: .semibold)
            title.frame = NSRect(x: 24, y: 177, width: 240, height: 26)
            let chooseButton = NSButton(title: "选择文件夹…", target: self, action: #selector(choose))
            chooseButton.frame = NSRect(x: 304, y: 172, width: 122, height: 34)
            pathLabel.font = .systemFont(ofSize: 13)
            pathLabel.textColor = .secondaryLabelColor
            pathLabel.lineBreakMode = .byTruncatingMiddle
            pathLabel.frame = NSRect(x: 24, y: 143, width: 396, height: 24)
            let hint = NSTextField(wrappingLabelWithString: "在菜单栏切换图标或列表视图。点击列表列头排序，再次点击可反向排列。")
            hint.font = .systemFont(ofSize: 12)
            hint.textColor = .secondaryLabelColor
            hint.frame = NSRect(x: 24, y: 103, width: 394, height: 35)
            login.target = self
            login.action = #selector(setLogin)
            login.frame = NSRect(x: 22, y: 72, width: 390, height: 23)
            openButton.target = self
            openButton.action = #selector(open)
            openButton.frame = NSRect(x: 17, y: 17, width: 138, height: 34)
            visibility.target = self
            visibility.action = #selector(toggle)
            visibility.frame = NSRect(x: 302, y: 17, width: 124, height: 34)
            visibility.keyEquivalent = "\r"
            for view in [title, chooseButton, pathLabel, hint, login, openButton, visibility] as [NSView] {
                window.contentView?.addSubview(view)
            }
            window.center()
            settings = window
        }
        updateControls()
        NSApp.activate(ignoringOtherApps: true)
        settings?.deminiaturize(nil)
        settings?.makeKeyAndOrderFront(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    @objc private func quit() { NSApp.terminate(nil) }
}

extension CanvasMain {
    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { canvas?.draggingEntered(sender) ?? [] }
    func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { canvas?.draggingUpdated(sender) ?? [] }
    func draggingExited(_ sender: NSDraggingInfo?) { canvas?.draggingExited(sender) }
    func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { canvas?.prepareForDragOperation(sender) ?? false }
    func performDragOperation(_ sender: NSDraggingInfo) -> Bool { canvas?.performDragOperation(sender) ?? false }
    func draggingEnded(_ sender: NSDraggingInfo) { canvas?.draggingEnded(sender) }
}
