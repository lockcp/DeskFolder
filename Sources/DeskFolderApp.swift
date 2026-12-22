import AppKit
import ApplicationServices
import Quartz
import ServiceManagement

final class DesktopSurface: NSWindow {
  private var focusRequestTime: TimeInterval?
  override var canBecomeMain: Bool { true }
  override var canBecomeKey: Bool { true }

  func focusCanvas() {
    guard isVisible, let canvas = contentView as? DesktopView else { return }
    makeFirstResponder(canvas)
    if NSApp.isActive {
      focusRequestTime = nil
      makeKeyAndOrderFront(nil)
      return
    }
    focusRequestTime = ProcessInfo.processInfo.systemUptime
    makeKeyAndOrderFront(nil)
    if #available(macOS 14.0, *) {
      NSApp.activate()
    } else {
      NSApp.activate(ignoringOtherApps: true)
    }
  }

  func completeFocusRequest() {
    guard let requested = focusRequestTime else { return }
    focusRequestTime = nil
    guard isVisible, NSApp.isActive, NSApp.modalWindow == nil,
      ProcessInfo.processInfo.systemUptime - requested < 1
    else { return }
    makeKeyAndOrderFront(nil)
  }

  override func sendEvent(_ event: NSEvent) {
    if let canvas = contentView as? DesktopView, !canvas.isListMode, attachedSheet == nil {
      switch event.type {
      case .leftMouseDown, .rightMouseDown:
        if !isKeyWindow || !NSApp.isActive { focusCanvas() }
      default:
        break
      }
    }
    super.sendEvent(event)
  }

  // Keep the controller in the main window chain while Quick Look owns key focus.
  override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
    isVisible && (contentView as? DesktopView)?.canSupplyQuickLook == true
  }

  override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
    guard let desktop = contentView as? DesktopView else { return }
    panel.delegate = desktop
    panel.dataSource = desktop
    desktop.beginPreviewNavigation(in: panel)
    desktop.loadPreviewSelection(in: panel)
  }

  override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
    (contentView as? DesktopView)?.endPreviewNavigation()
    panel.delegate = nil
    panel.dataSource = nil
  }

  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
    // The list frame has already been clamped to the workspace.
    frameRect
  }
}

private final class InboxSurface: NSWindow {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}

@main
final class DeskFolderApp: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate,
  NSDraggingDestination
{
  private let prefs = UserDefaults.standard
  private var bar: NSStatusItem!
  private let updates = UpdateChecker()
  private var surface: DesktopSurface?
  private lazy var canvas: DesktopView? = DesktopView(frame: .zero)
  private var searchKeyMonitor: Any?
  private var inboxSurfaces: [InboxSurface] = []
  private var inboxMonitors: [Any] = []
  private var inboxDragTimer: Timer?
  private var pendingInboxHide: DispatchWorkItem?
  private var inboxDragCancelled = false
  private var adjustingSurface = false
  private var settings: NSWindow?
  private var folder: URL?
  private var hidden = false
  private let hoverRevealKey = "DeskFolderRevealListOnHover"
  private var hoverRevealTimer: Timer?
  private var hoverGate = HoverGate()
  private var idleDragGeneration = NSPasteboard(name: .drag).changeCount
  private let hoverReveal = NSButton(
    checkboxWithTitle: ui("鼠标移入列表区域时显示，移出时隐藏", "Show the list on desktop hover and hide it on exit"), target: nil, action: nil)
  private let shortcutKey = "DeskFolderDesktopVisibilityShortcut"
  private var visibilityShortcut: DesktopVisibilityShortcut?
  private var visibilityHotKey: DesktopVisibilityHotKey?
  private let searchShortcutKey = "DeskFolderSearchShortcut"
  private var searchShortcut: DesktopVisibilityShortcut? = .defaultSearch
  private enum ShortcutKind { case visibility, search }
  private var recordingShortcut: ShortcutKind?
  private var shortcutMonitor: Any?
  private var shortcutStatusMessage = ""
  private var searchShortcutStatusMessage = ""
  private let recordShortcut = NSButton(title: ui("录制快捷键…", "Record Shortcut…"), target: nil, action: nil)
  private let clearShortcut = NSButton(title: ui("清除", "Clear"), target: nil, action: nil)
  private let shortcutStatus = NSTextField(labelWithString: "")
  private let recordSearchShortcut = NSButton(title: ui("录制快捷键…", "Record Shortcut…"), target: nil, action: nil)
  private let clearSearchShortcut = NSButton(title: ui("清除", "Clear"), target: nil, action: nil)
  private let resetSearchShortcut = NSButton(title: ui("恢复默认", "Reset"), target: nil, action: nil)
  private let searchShortcutStatus = NSTextField(labelWithString: "")
  private let pathLabel = NSTextField(labelWithString: "")
  private let visibility = NSButton(title: ui("显示桌面", "Show Desktop"), target: nil, action: nil)
  private let openButton = NSButton(title: ui("在访达中打开", "Open in Finder"), target: nil, action: nil)
  private let login = NSButton(checkboxWithTitle: ui("登录时启动", "Launch at login"), target: nil, action: nil)
  private let finderMove = NSButton(
    checkboxWithTitle: ui("启用访达文件剪切", "Enable cut and paste in Finder"), target: nil, action: nil)
  private let finderStatus = NSTextField(labelWithString: "")
  private let desktopDrops = NSButton(
    checkboxWithTitle: ui("在整个桌面识别文件拖入", "Accept file drops across the desktop"), target: nil, action: nil)
  private let dropPath = NSTextField(labelWithString: "")
  private let resetDropPath = NSButton(title: ui("恢复默认", "Reset"), target: nil, action: nil)
  private var appName: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? ui("文件夹桌面", "DeskFolder")
  }

  @MainActor static func main() {
    let app = NSApplication.shared
    Interface.applyAppearance()
    let delegate = DeskFolderApp()
    app.setActivationPolicy(.accessory)
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.servicesMenu = NSMenu(title: ui("系统服务", "Services"))
    NSApp.registerServicesMenuSendTypes(DesktopView.serviceTypes, returnTypes: [])
    bar = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let menu = NSMenu()
    menu.delegate = self
    menu.autoenablesItems = false
    bar.menu = menu
    searchKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, self.shouldHandleSearchKey(event) else { return event }
      if !event.isARepeat { self.toggleDesktopSearch(nil) }
      return nil
    }
    NotificationCenter.default.addObserver(
      self, selector: #selector(screenChanged),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(trashFailed(_:)),
      name: Notification.Name("CanvasTrashFailed"), object: nil)
    NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(activeAppChanged),
      name: NSWorkspace.didActivateApplicationNotification, object: nil)
    hidden = prefs.bool(forKey: "CanvasHidden")
    if let path = prefs.string(forKey: "CanvasFolder"), validFolder(path) {
      folder = URL(fileURLWithPath: path, isDirectory: true)
    }
    if let data = prefs.data(forKey: shortcutKey),
      let shortcut = try? JSONDecoder().decode(DesktopVisibilityShortcut.self, from: data),
      shortcut.isValid
    {
      visibilityShortcut = shortcut
      visibilityHotKey = registerVisibilityHotKey(shortcut)
      if visibilityHotKey == nil { shortcutStatusMessage = ui("快捷键不可用，请重新录制。", "Shortcut unavailable. Record a different one.") }
    }
    if let data = prefs.data(forKey: searchShortcutKey) {
      let saved = try? JSONDecoder().decode(DesktopVisibilityShortcut.self, from: data)
      searchShortcut = data.isEmpty ? nil : (saved.flatMap { $0.isValid ? $0 : nil } ?? .defaultSearch)
    }
    updateSearchShortcut()
    refreshSurface()
    updates.schedule()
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
    canvas?.cancelPanelGesture()
    if surface == nil {
      refreshSurface()
      return
    }
    updateSurfaceFrame()
    refreshInboxSurfaces()
    updateHoverReveal()
  }

  private func updateSurfaceFrame() {
    guard !adjustingSurface, let panel = surface, let view = canvas,
      let workspace = NSScreen.screens.first?.visibleFrame
    else { return }
    adjustingSurface = true
    defer { adjustingSurface = false }

    // The panel alone owns screen placement. Its content always draws at (0, 0).
    view.workspaceSize = workspace.size
    let frame: NSRect
    if view.isListMode {
      frame = DesktopView.windowRect(for: view.interactiveListFrame, in: workspace)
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
        let panel = DesktopSurface(
          contentRect: frame, styleMask: [.borderless],
          backing: .buffered, defer: false, screen: screen)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.isExcludedFromWindowsMenu = true
        panel.ignoresMouseEvents = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        let view = canvas ?? DesktopView(frame: .zero)
        view.frame = NSRect(origin: .zero, size: frame.size)
        view.workspaceSize = frame.size
        panel.delegate = self
        panel.contentView = view
        panel.initialFirstResponder = view
        panel.registerForDraggedTypes(DesktopView.dropTypes)
        surface = panel
        canvas = view
        view.onInteractionFrameChange = { [weak self] in self?.updateSurfaceFrame() }
        // A fast pass through the panel may fall between two timer ticks.
        view.onListBoundary = { [weak self] entered in
          guard let self, self.usesHoverReveal else { return }
          if entered { self.hoverGate.cancelRequest() }
          else { DispatchQueue.main.async { [weak self] in self?.updateHoverReveal() } }
        }
        view.onViewModeChange = { [weak self] in
          self?.refreshInboxSurfaces()
          self?.canvas?.refreshFinderCut()
          self?.updateSurfaceBackground()
          self?.refreshHoverReveal()
          self?.updateVisibilityControls()
        }
      }
      canvas?.setFolder(folder)
      updateSurfaceFrame()
      updateSurfaceBackground()
    } else {
      canvas?.closeQuickLook()
      canvas?.cancelPanelGesture()
      surface?.orderOut(nil)
    }
    refreshHoverReveal()
    refreshInboxSurfaces()
    canvas?.refreshFinderCut()
    updateControls()
  }

  private var usesHoverReveal: Bool {
    !hidden && folder != nil && canvas?.isListMode == true && prefs.bool(forKey: hoverRevealKey)
  }

  private func refreshHoverReveal() {
    guard usesHoverReveal else {
      hoverRevealTimer?.invalidate()
      hoverRevealTimer = nil
      hoverGate = HoverGate()
      if !hidden && folder != nil { surface?.orderFrontRegardless() }
      return
    }
    if hoverRevealTimer == nil {
      // Poll the screen position so an ordered-out window never catches clicks.
      let timer = Timer(timeInterval: 0.10, repeats: true) { [weak self] _ in
        self?.updateHoverReveal()
      }
      hoverRevealTimer = timer
      RunLoop.main.add(timer, forMode: .common)
    }
    updateHoverReveal()
  }

  // Ignore the desktop layer and transient system overlays. Show Desktop may leave the
  // previous application active with all of its document windows pushed offscreen.
  private func canReveal(at point: NSPoint, dragging: Bool) -> Bool {
    guard let screen = NSScreen.screens.first else { return false }
    let front = NSWorkspace.shared.frontmostApplication
    let desktopActive = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier
      || front?.bundleIdentifier == "com.apple.finder"
    guard let records = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
      kCGNullWindowID) as? [[String: Any]] else { return desktopActive || dragging }
    let location = CGPoint(x: point.x, y: screen.frame.maxY - point.y)
    let ownPanel = surface?.windowNumber
    let frontPID = front?.processIdentifier
    let desktop = CGRect(origin: .zero, size: screen.frame.size).insetBy(dx: 48, dy: 48)
    for row in records {
      if let ownPanel, row[kCGWindowNumber as String] as? Int == ownPanel { continue }
      guard let layer = row[kCGWindowLayer as String] as? Int else { continue }
      // Include floating panels belonging to the active app, but not system overlays
      // or a drag image following the pointer.
      let foregroundPanel = !dragging && layer > 0 && frontPID != nil
        && (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == frontPID
      guard layer == 0 || foregroundPanel,
        (row[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
        let bounds = row[kCGWindowBounds as String] as? [String: Any],
        let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary)
      else { continue }
      if rect.contains(location) { return false }
      if !desktopActive && !dragging && desktop.intersects(rect) { return false }
    }
    return desktopActive || dragging || front != nil
  }

  private func updateHoverReveal() {
    guard usesHoverReveal, let surface else { return }
    let point = NSEvent.mouseLocation
    let inside = surface.frame.contains(point)
    let buttons = NSEvent.pressedMouseButtons
    let board = NSPasteboard(name: .drag)
    if buttons == 0 { idleDragGeneration = board.changeCount }
    let fileDrag = inside && buttons & 1 != 0 && board.changeCount != idleDragGeneration
      && board.availableType(from: DesktopView.dropTypes) != nil
    let clear = inside && canReveal(at: point, dragging: fileDrag)
    let holding = HoverGate.holding(visible: surface.isVisible,
      modal: surface.attachedSheet != nil || NSApp.modalWindow != nil,
      preview: canvas?.isPreviewing == true, menu: canvas?.trackingContextMenu == true,
      leftDown: buttons & 1 != 0, tracking: canvas?.trackingListGesture == true,
      receiving: canvas?.isReceivingFileDrag == true)
    let shouldShow = hoverGate.visible(inside: inside, permitted: clear,
      dragging: fileDrag && clear, holding: holding, point: point)
    guard shouldShow != surface.isVisible else { return }
    if shouldShow {
      updateSurfaceFrame()
      surface.orderFrontRegardless()
    } else {
      canvas?.cancelPanelGesture()
      surface.orderOut(nil)
    }
    updateVisibilityControls()
  }

  @objc private func setHoverReveal(_ sender: NSButton) {
    applyHoverReveal(sender.state == .on)
  }

  @objc private func toggleHoverReveal() {
    applyHoverReveal(!usesHoverReveal)
  }

  private func applyHoverReveal(_ enabled: Bool) {
    guard folder != nil else { updateControls(); return }
    prefs.set(enabled, forKey: hoverRevealKey)
    hoverGate = HoverGate()
    if enabled {
      hidden = false
      prefs.set(false, forKey: "CanvasHidden")
      // A launch in fixed-hidden mode has no window and has not restored the view mode.
      if surface == nil { refreshSurface() }
      if let canvas, !canvas.isListMode { canvas.toggleListMode() }
      hoverGate.requestShow()
    }
    refreshHoverReveal()
    refreshInboxSurfaces()
    updateControls()
  }

  private var desktopSearchAvailable: Bool {
    !hidden && surface?.isVisible == true
  }

  private func updateSurfaceBackground() {
    guard let surface, let canvas else { return }
    // Keep unpainted icon-mode pixels eligible for desktop mouse events.
    surface.backgroundColor = canvas.isListMode ? .clear : NSColor.black.withAlphaComponent(0.004)
  }

  @objc private func toggleDesktopSearch(_ sender: NSMenuItem?) {
    guard desktopSearchAvailable, NSApp.modalWindow == nil, surface?.attachedSheet == nil else { return }
    if sender != nil, let event = NSApp.currentEvent, event.type == .keyDown,
      canvas?.searchShortcut?.matches(event) == true
    {
      guard shouldHandleSearchKey(event), !event.isARepeat else { return }
    }
    canvas?.toggleDesktopSearch()
  }

  private func shouldHandleSearchKey(_ event: NSEvent) -> Bool {
    guard desktopSearchAvailable, NSApp.isActive, NSApp.modalWindow == nil,
      let surface, surface.attachedSheet == nil, let canvas,
      canvas.searchShortcut?.matches(event) == true, canvas.allowsSearchKeyboardInput
    else { return false }
    if let keyWindow = NSApp.keyWindow, keyWindow !== surface { return false }
    if let source = event.window { return source === surface }
    return event.windowNumber == 0 && (NSApp.keyWindow === surface || NSApp.mainWindow === surface)
  }

  @objc private func activeAppChanged() {
    if NSWorkspace.shared.frontmostApplication?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
      hoverGate.cancelRequest()
    }
    updateHoverReveal()
    canvas?.refreshFinderCut()
    if settings?.isVisible == true { updateFinderStatus() }
  }

  private func updateFinderStatus() {
    finderStatus.stringValue = finderMove.state == .on
      ? (canvas?.finderCutStatus ?? ui("请授权辅助功能", "Allow Accessibility access"))
      : ui("开启后，访达和 DeskFolder 的两种视图都支持互通剪切", "Use Cut and Paste between Finder and both DeskFolder views.")
    finderStatus.toolTip = finderStatus.stringValue
  }

  private func resetInboxSurfaces() {
    inboxMonitors.forEach(NSEvent.removeMonitor)
    inboxMonitors.removeAll()
    inboxDragCancelled = false
    endInboxDrag()
    inboxSurfaces.removeAll()
  }

  private func refreshInboxSurfaces() {
    resetInboxSurfaces()
    guard !hidden, folder != nil, canvas?.isListMode == true,
      prefs.bool(forKey: DesktopView.wholeDesktopDropKey) else { return }
    inboxSurfaces = NSScreen.screens.map { screen in
      let panel = InboxSurface(contentRect: screen.visibleFrame, styleMask: [.borderless],
        backing: .buffered, defer: false, screen: screen)
      panel.isOpaque = false
      // A small alpha gives the window a hit region while a drag is in progress.
      panel.backgroundColor = NSColor.black.withAlphaComponent(0.004)
      panel.hasShadow = false
      panel.hidesOnDeactivate = false
      panel.isReleasedWhenClosed = false
      panel.isExcludedFromWindowsMenu = true
      panel.level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 2)
      panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
      panel.delegate = self
      panel.registerForDraggedTypes(DesktopView.dropTypes)
      return panel
    }
    let events: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
    if let global = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { [weak self] event in
      self?.handleInboxEvent(event)
    }) { inboxMonitors.append(global) }
    if let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp, .keyDown], handler: { [weak self] event in
      self?.handleInboxEvent(event)
      return event
    }) { inboxMonitors.append(local) }
  }

  private func handleInboxEvent(_ event: NSEvent) {
    switch event.type {
    case .leftMouseDown:
      inboxDragCancelled = false
      endInboxDrag()
      beginInboxTracking(from: NSEvent.mouseLocation)
    case .leftMouseDragged:
      if !inboxDragCancelled, inboxDragTimer == nil { beginInboxTracking(from: nil) }
    case .leftMouseUp:
      inboxDragCancelled = false
      endInboxDrag(afterDrop: true)
    case .keyDown where event.keyCode == 53:
      inboxDragCancelled = inboxDragTimer != nil
      endInboxDrag()
    default: break
    }
  }

  private func beginInboxTracking(from start: NSPoint?) {
    guard !inboxSurfaces.isEmpty, CGEventSource.buttonState(.combinedSessionState, button: .left)
    else { return }
    pendingInboxHide?.cancel()
    pendingInboxHide = nil
    // AppKit drag sessions can consume mouseDragged and mouseUp. Sample only while held.
    let timer = Timer(timeInterval: 0.03, repeats: true) { [weak self] timer in
      guard let self else { timer.invalidate(); return }
      guard CGEventSource.buttonState(.combinedSessionState, button: .left) else {
        self.endInboxDrag(afterDrop: true)
        return
      }
      guard self.inboxSurfaces.first?.isVisible == false else { return }
      let point = NSEvent.mouseLocation
      if let start, hypot(point.x - start.x, point.y - start.y) < 4 { return }
      for panel in self.inboxSurfaces { panel.orderFrontRegardless() }
    }
    inboxDragTimer = timer
    RunLoop.main.add(timer, forMode: .common)
    if start == nil { timer.fire() }
  }

  private func endInboxDrag(afterDrop: Bool = false) {
    inboxDragTimer?.invalidate()
    inboxDragTimer = nil
    pendingInboxHide?.cancel()
    pendingInboxHide = nil
    guard inboxSurfaces.contains(where: { $0.isVisible }) else { return }
    if afterDrop {
      // The physical release may precede delivery of performDragOperation.
      let hide = DispatchWorkItem { [weak self] in self?.endInboxDrag() }
      pendingInboxHide = hide
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: hide)
    } else {
      for panel in inboxSurfaces { panel.orderOut(nil) }
    }
  }

  private func updateVisibilityControls() {
    hoverReveal.isEnabled = folder != nil
    hoverReveal.state = usesHoverReveal ? .on : .off
    let paused = !usesHoverReveal && prefs.bool(forKey: hoverRevealKey)
    hoverReveal.title = paused ? ui("恢复列表悬停显示（已暂停）", "Resume list on hover (paused)")
      : ui("鼠标移入列表区域时显示，移出时隐藏", "Show the list on desktop hover and hide it on exit")
    let shown = surface?.isVisible == true
    let image = NSImage(
      systemSymbolName: shown ? "desktopcomputer" : "rectangle.dashed",
      accessibilityDescription: appName)
    image?.isTemplate = true
    bar.button?.image = image
    let status = shown ? ui("已显示", "Visible") : (usesHoverReveal ? ui("等待鼠标移入列表", "Waiting for desktop hover") : ui("已隐藏", "Hidden"))
    bar.button?.toolTip = appName + " · " + status
    visibility.title = !hidden && folder != nil ? ui("隐藏桌面", "Hide Desktop") : ui("显示桌面", "Show Desktop")
    visibility.isEnabled = folder != nil
  }

  private func updateControls() {
    updateVisibilityControls()
    updateShortcutControls()
    pathLabel.stringValue =
      folder.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? ui("请选择要显示在桌面上的文件夹", "Choose a folder to display on your desktop")
    pathLabel.toolTip = folder?.path
    openButton.isEnabled = folder != nil
    let status = SMAppService.mainApp.status
    login.state = status == .enabled || status == .requiresApproval ? .on : .off
    finderMove.state = prefs.bool(forKey: FinderPasteBridge.preference) ? .on : .off
    finderMove.title = ui("启用访达文件剪切", "Enable cut and paste in Finder")
      + (finderMove.state == .on && !AXIsProcessTrusted() ? ui("（待授权辅助功能）", " (Accessibility required)") : "")
    updateFinderStatus()
    desktopDrops.state = prefs.bool(forKey: DesktopView.wholeDesktopDropKey) ? .on : .off
    let target = prefs.object(forKey: DesktopView.desktopDropPathKey)
    let path = target as? String
    dropPath.stringValue = path.map { ($0 as NSString).abbreviatingWithTildeInPath }
      ?? (target == nil ? ui("当前浏览的文件夹", "Current folder") : ui("无效目录，请重新选择", "Invalid folder. Choose another."))
    dropPath.toolTip = path
    resetDropPath.isEnabled = target != nil
    login.title = status == .requiresApproval ? ui("登录时启动（等待系统批准）", "Launch at login (awaiting approval)") : ui("登录时启动", "Launch at login")
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    func entry(
      _ title: String, _ action: Selector?, _ symbol: String, _ enabled: Bool = true,
      _ key: String = ""
    ) {
      let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
      item.target = self
      item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      item.isEnabled = enabled && action != nil
      menu.addItem(item)
    }
    entry(folder.map { String($0.lastPathComponent.prefix(36)) } ?? ui("未选择文件夹", "No folder selected"), nil, "folder")
    menu.addItem(.separator())
    entry(hidden ? ui("显示桌面", "Show Desktop") : ui("隐藏桌面", "Hide Desktop"), #selector(toggle), hidden ? "eye" : "eye.slash", folder != nil)
    entry(ui("选择文件夹…", "Choose Folder…"), #selector(choose), "folder.badge.plus")
    addFolderMenus(to: menu)
    entry(ui("在访达中打开", "Open in Finder"), #selector(open), "arrow.up.forward.square", folder != nil)
    menu.addItem(.separator())
    let list = canvas?.isListMode == true
    entry(ui("图标视图", "Icon View"), #selector(showIcons), "square.grid.2x2", canvas != nil, "1")
    menu.items.last?.state = list ? .off : .on
    entry(ui("列表视图", "List View"), #selector(showList), "list.bullet", canvas != nil, "2")
    menu.items.last?.state = list ? .on : .off
    entry(ui("悬停显示列表", "Show List on Hover"), #selector(toggleHoverReveal),
      "cursorarrow.rays", folder != nil)
    menu.items.last?.state = usesHoverReveal ? .on : .off
    if list {
      entry(ui("不透明背景", "Opaque Background"), #selector(toggleListBackground), "rectangle.fill")
      menu.items.last?.state = canvas?.hasOpaqueListBackground == true ? .on : .off
    }
    if desktopSearchAvailable {
      entry(list ? ui("搜索当前列表", "Search List") : ui("搜索桌面图标", "Search Icons"), #selector(toggleDesktopSearch(_:)), "magnifyingglass")
      if let item = menu.items.last { canvas?.searchShortcut?.configureMenuItem(item) }
    }
    menu.addItem(.separator())
    entry(ui("设置…", "Settings…"), #selector(showSettings), "gearshape", true, ",")
    entry(updates.menuTitle, #selector(checkForUpdates), "arrow.triangle.2.circlepath",
      !updates.checkingManually)
    entry(ui("退出", "Quit ") + appName, #selector(quit), "power", true, "q")
  }

  @objc private func showIcons() {
    guard let canvas else { return }
    if canvas.isListMode { canvas.toggleListMode() }
    canvas.focus()
  }

  @objc private func toggleListBackground() {
    canvas?.toggleListBackground()
  }

  @objc private func showList() {
    guard let canvas else { return }
    if hidden { toggle() }
    if !canvas.isListMode { canvas.toggleListMode() }
    if usesHoverReveal {
      hoverGate.requestShow()
      updateHoverReveal()
    }
    canvas.focus()
  }

  @objc private func open() {
    guard let folder else { return }
    NSWorkspace.shared.open(folder)
  }

  @objc private func toggle() {
    guard folder != nil else {
      showSettings()
      return
    }
    hidden.toggle()
    if usesHoverReveal { hoverGate.requestShow() }
    prefs.set(hidden, forKey: "CanvasHidden")
    refreshSurface()
    if !hidden { canvas?.focus() }
  }

  private let favoritesKey = "DeskFolderFavoritePaths"
  private let inboxKey = "DeskFolderInboxPath"
  private var favorites: [String] { prefs.stringArray(forKey: favoritesKey) ?? [] }

  private func addFolderMenus(to menu: NSMenu) {
    @discardableResult
    func add(_ menu: NSMenu, _ title: String, _ symbol: String, _ action: Selector? = nil)
      -> NSMenuItem
    {
      let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
      item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      item.target = self
      return item
    }
    let starred = NSMenu()
    starred.autoenablesItems = false
    add(menu, ui("常用文件夹", "Favorites"), "star").submenu = starred
    let paths = favorites
    let current = folder?.path
    let saved = current.map(paths.contains) ?? false
    add(starred, saved ? ui("取消收藏当前文件夹", "Remove Current Folder from Favorites") : ui("收藏当前文件夹", "Add Current Folder to Favorites"), saved ? "star.slash" : "star",
      #selector(toggleFavorite)).isEnabled = current != nil
    if !paths.isEmpty {
      starred.addItem(.separator())
      let remove = NSMenu()
      let names = paths.map { URL(fileURLWithPath: $0, isDirectory: true).lastPathComponent }
      let counts = Dictionary(grouping: names, by: { $0 })
      for (path, name) in zip(paths, names) {
        let label = counts[name]?.count == 1 ? name : (path as NSString).abbreviatingWithTildeInPath
        let title = label.count > 42 ? "…" + String(label.suffix(41)) : label
        let item = add(starred, title, "folder", #selector(switchFavorite(_:)))
        item.state = path == current ? .on : .off
        let deletion = add(remove, title, "star.slash", #selector(removeFavorite(_:)))
        for entry in [item, deletion] {
          entry.toolTip = path
          entry.representedObject = path
        }
      }
      starred.addItem(.separator())
      add(starred, ui("移除收藏", "Remove Favorite"), "star.slash").submenu = remove
    }
    let inbox = NSMenu()
    add(menu, ui("待整理", "Inbox"), "tray").submenu = inbox
    add(inbox, ui("选择待整理文件夹…", "Choose Inbox Folder…"), "folder.badge.plus", #selector(chooseInbox))
    if let path = prefs.string(forKey: inboxKey) {
      let name = URL(fileURLWithPath: path, isDirectory: true).lastPathComponent
      add(inbox, ui("打开「", "Open “") + String(name.prefix(28)) + ui("」", "”"), "folder", #selector(openInbox)).toolTip = path
      add(inbox, ui("取消设置", "Clear Inbox Folder"), "xmark.circle", #selector(clearInbox))
    }
  }

  @objc private func toggleFavorite() {
    guard let path = folder?.path else { return }
    let paths = favorites
    prefs.set(paths.contains(path) ? paths.filter { $0 != path } : paths + [path], forKey: favoritesKey)
  }

  @objc private func removeFavorite(_ sender: NSMenuItem) {
    guard let path = sender.representedObject as? String else { return }
    prefs.set(favorites.filter { $0 != path }, forKey: favoritesKey)
  }

  @objc private func switchFavorite(_ sender: NSMenuItem) {
    guard let path = sender.representedObject as? String else { return }
    showFolder(URL(fileURLWithPath: path, isDirectory: true))
  }

  @objc private func chooseInbox() {
    guard let choice = pickFolder(ui("选择待整理文件夹", "Choose Inbox Folder")) else { return }
    guard validFolder(choice.path), FileManager.default.isWritableFile(atPath: choice.path) else {
      alert(ui("无法读写所选文件夹，请检查访问权限。", "Check read and write access to the selected folder."))
      return
    }
    prefs.set(choice.path, forKey: inboxKey)
  }

  @objc private func openInbox() {
    guard let path = prefs.string(forKey: inboxKey) else { return }
    if !validFolder(path) || !NSWorkspace.shared.open(URL(fileURLWithPath: path, isDirectory: true)) {
      alert(ui("无法打开待整理文件夹，请检查位置或重新选择。", "Unable to open the inbox. Check its location or choose another folder."))
    }
  }

  @objc private func setDesktopDrops() {
    prefs.set(desktopDrops.state == .on, forKey: DesktopView.wholeDesktopDropKey)
    refreshInboxSurfaces()
  }

  @objc private func chooseDropPath() {
    guard let choice = pickFolder(ui("选择列表外桌面拖入的目标文件夹", "Choose a Destination for Drops Outside the List")) else { return }
    guard DesktopView.desktopDropDestination(current: choice, configured: choice.path) != nil else {
      alert(ui("无法读写所选文件夹，请检查访问权限。", "Check read and write access to the selected folder."))
      return
    }
    prefs.set(choice.path, forKey: DesktopView.desktopDropPathKey)
    updateControls()
  }

  @objc private func clearDropPath() {
    prefs.removeObject(forKey: DesktopView.desktopDropPathKey)
    updateControls()
  }

  @objc private func clearInbox() {
    prefs.removeObject(forKey: inboxKey)
  }

  @objc private func choose() {
    if let choice = pickFolder(ui("选择桌面文件夹", "Choose Desktop Folder")) { showFolder(choice) }
  }

  private func pickFolder(_ title: String) -> URL? {
    NSApp.activate(ignoringOtherApps: true)
    let picker = NSOpenPanel()
    picker.canChooseDirectories = true
    picker.canChooseFiles = false
    picker.allowsMultipleSelection = false
    picker.canCreateDirectories = true
    picker.prompt = ui("选择", "Choose")
    picker.directoryURL = folder
    picker.title = title
    return picker.runModal() == .OK ? picker.url?.standardizedFileURL : nil
  }

  private func showFolder(_ choice: URL) {
    guard validFolder(choice.path) else {
      alert(ui("无法读取所选文件夹，请检查访问权限。", "Check read access to the selected folder."))
      return
    }
    canvas?.closeQuickLook()
    folder = choice
    hidden = false
    if usesHoverReveal { hoverGate.requestShow() }
    prefs.set(choice.path, forKey: "CanvasFolder")
    prefs.set(false, forKey: "CanvasHidden")
    refreshSurface()
    canvas?.focus()
  }

  @objc private func setFinderMove() {
    let enabled = finderMove.state == .on
    prefs.set(enabled, forKey: FinderPasteBridge.preference)
    if enabled && !AXIsProcessTrusted() {
      let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
      _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
    }
    canvas?.refreshFinderCut()
    updateControls()
  }

  func applicationDidBecomeActive(_ notification: Notification) {
    updateSurfaceFrame()
    surface?.completeFocusRequest()
    if settings?.isVisible == true { updateControls() }
  }

  func applicationWillResignActive(_ notification: Notification) {
    canvas?.cancelPanelGesture()
    if shortcutMonitor != nil { finishShortcutRecording() }
  }

  func windowWillClose(_ notification: Notification) {
    if notification.object as? NSWindow === settings, shortcutMonitor != nil {
      finishShortcutRecording()
    }
  }

  private func registerVisibilityHotKey(_ shortcut: DesktopVisibilityShortcut) -> DesktopVisibilityHotKey? {
    DesktopVisibilityHotKey(shortcut: shortcut) { [weak self] in
      guard let self, self.folder != nil, NSApp.modalWindow == nil else { return }
      self.toggle()
    }
  }

  private func updateShortcutControls() {
    func updateRow(
      _ kind: ShortcutKind, _ button: NSButton, _ status: NSTextField,
      shortcut: DesktopVisibilityShortcut?, message: String
    ) {
      let recording = recordingShortcut == kind
      button.title = recording ? ui("取消录制", "Cancel Recording") : ui("录制快捷键…", "Record Shortcut…")
      let title = shortcut?.label ?? ui("未设置", "Not set")
      if recording {
        status.stringValue = message.isEmpty ? ui("按组合键，或按 Esc 取消。", "Press a shortcut or Esc to cancel.") : message
      } else {
        status.stringValue = message.isEmpty ? title : title + " · " + message
      }
      status.toolTip = status.stringValue
    }
    updateRow(.visibility, recordShortcut, shortcutStatus,
      shortcut: visibilityShortcut, message: shortcutStatusMessage)
    let startupConflict = searchShortcut?.conflicts(with: visibilityShortcut) == true
    updateRow(.search, recordSearchShortcut, searchShortcutStatus,
      shortcut: searchShortcut, message: startupConflict && searchShortcutStatusMessage.isEmpty
      ? ui("与显示或隐藏快捷键冲突。", "Conflicts with the desktop visibility shortcut.") : searchShortcutStatusMessage)
    clearShortcut.isEnabled = visibilityShortcut != nil
    clearSearchShortcut.isEnabled = searchShortcut != nil
  }

  private func setShortcutMessage(_ message: String, for kind: ShortcutKind) {
    if kind == .visibility { shortcutStatusMessage = message }
    else { searchShortcutStatusMessage = message }
  }

  @objc private func beginShortcutRecording(_ sender: NSButton) {
    let kind: ShortcutKind = sender === recordSearchShortcut ? .search : .visibility
    if let previous = recordingShortcut {
      setShortcutMessage("", for: previous)
      finishShortcutRecording()
      if previous == kind { return }
    }
    setShortcutMessage("", for: kind)
    recordingShortcut = kind
    visibilityHotKey = nil
    shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, let settings = self.settings, event.window === settings else { return event }
      if !event.isARepeat {
        if event.keyCode == 53 {
          self.setShortcutMessage("", for: kind)
          self.finishShortcutRecording()
        } else if let shortcut = DesktopVisibilityShortcut(event: event) {
          self.finishShortcutRecording(with: shortcut)
        } else {
          self.setShortcutMessage(ui("请使用包含 ⌘、⌃ 或 ⌥ 的组合键。", "Include ⌘, ⌃ or ⌥ in the shortcut."), for: kind)
          self.updateShortcutControls()
        }
      }
      return nil
    }
    if shortcutMonitor == nil {
      setShortcutMessage(ui("无法开始录制。", "Could not start recording."), for: kind)
      finishShortcutRecording()
    }
    updateShortcutControls()
  }

  private func finishShortcutRecording(with shortcut: DesktopVisibilityShortcut? = nil) {
    if let shortcutMonitor { NSEvent.removeMonitor(shortcutMonitor) }
    shortcutMonitor = nil
    let kind = recordingShortcut
    recordingShortcut = nil
    if let shortcut, let kind {
      let other = kind == .visibility ? searchShortcut : visibilityShortcut
      if shortcut.conflicts(with: other) {
        setShortcutMessage(kind == .visibility ? ui("与搜索快捷键冲突。", "Conflicts with the search shortcut.") : ui("与显示或隐藏快捷键冲突。", "Conflicts with the desktop visibility shortcut."), for: kind)
      } else if shortcut.conflictsWithDesktopCommand {
        setShortcutMessage(ui("此组合键已用于文件操作或其他命令。", "This shortcut is already assigned to another command."), for: kind)
      } else if kind == .search {
        storeSearchShortcut(shortcut)
      } else if let registered = registerVisibilityHotKey(shortcut),
        let data = try? JSONEncoder().encode(shortcut)
      {
        visibilityShortcut = shortcut
        visibilityHotKey = registered
        prefs.set(data, forKey: shortcutKey)
        shortcutStatusMessage = ""
      } else {
        shortcutStatusMessage = ui("组合键已被占用或不可用。", "Shortcut in use or unavailable.")
      }
    }
    if visibilityHotKey == nil, let visibilityShortcut {
      visibilityHotKey = registerVisibilityHotKey(visibilityShortcut)
      if visibilityHotKey == nil { shortcutStatusMessage = ui("快捷键不可用，请重新录制。", "Shortcut unavailable. Record a different one.") }
    }
    updateSearchShortcut()
    updateShortcutControls()
  }

  @objc private func removeVisibilityShortcut() {
    if let shortcutMonitor { NSEvent.removeMonitor(shortcutMonitor) }
    shortcutMonitor = nil
    recordingShortcut = nil
    visibilityShortcut = nil
    visibilityHotKey = nil
    shortcutStatusMessage = ""
    prefs.removeObject(forKey: shortcutKey)
    updateSearchShortcut()
    updateShortcutControls()
  }

  private func updateSearchShortcut() {
    let conflicts = searchShortcut?.conflicts(with: visibilityShortcut) == true
    canvas?.searchShortcut = conflicts ? nil : searchShortcut
  }

  private func storeSearchShortcut(_ shortcut: DesktopVisibilityShortcut?) {
    if let shortcut {
      guard let data = try? JSONEncoder().encode(shortcut) else { return }
      prefs.set(data, forKey: searchShortcutKey)
    } else {
      prefs.set(Data(), forKey: searchShortcutKey)
    }
    searchShortcut = shortcut
    searchShortcutStatusMessage = ""
    updateSearchShortcut()
  }

  @objc private func removeSearchShortcut() {
    if recordingShortcut != nil { finishShortcutRecording() }
    storeSearchShortcut(nil)
    updateShortcutControls()
  }

  @objc private func restoreSearchShortcut() {
    if recordingShortcut != nil { finishShortcutRecording() }
    let shortcut = DesktopVisibilityShortcut.defaultSearch
    if shortcut.conflicts(with: visibilityShortcut) {
      searchShortcutStatusMessage = ui("默认 ⌘F 与显示或隐藏快捷键冲突。", "⌘F conflicts with the desktop visibility shortcut.")
    } else {
      storeSearchShortcut(shortcut)
    }
    updateShortcutControls()
  }

  @objc private func setLogin() {
    do {
      let service = SMAppService.mainApp
      if login.state == .on {
        try service.register()
        if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
      } else {
        try service.unregister()
      }
    } catch { alert(ui("登录项设置失败。\n", "Could not update login items.\n") + error.localizedDescription) }
    updateControls()
  }

  private func alert(_ text: String) {
    let alert = NSAlert()
    alert.messageText = appName
    alert.informativeText = text
    alert.runModal()
  }

  @objc private func checkForUpdates() { updates.check(manual: true) }

  @objc private func setAutomaticUpdates(_ control: NSButton) {
    updates.automatic = control.state == .on
  }

  private let appearanceOptions = ["system", "light", "dark"]
  private let languageOptions = ["system", "zh", "en"]

  @objc private func chooseAppearance(_ button: NSPopUpButton) {
    guard appearanceOptions.indices.contains(button.indexOfSelectedItem) else { return }
    prefs.set(appearanceOptions[button.indexOfSelectedItem], forKey: Interface.appearanceKey)
    Interface.applyAppearance()
  }

  @objc private func chooseLanguage(_ button: NSPopUpButton) {
    guard languageOptions.indices.contains(button.indexOfSelectedItem) else { return }
    prefs.set(languageOptions[button.indexOfSelectedItem], forKey: Interface.languageKey)
    if recordingShortcut != nil { finishShortcutRecording() }
    shortcutStatusMessage = ""
    searchShortcutStatusMessage = ""
    NSApp.servicesMenu?.title = ui("系统服务", "Services")
    canvas?.refreshLanguage()
    let oldWindow = settings
    let origin = oldWindow?.frame.origin
    settings = nil
    oldWindow?.orderOut(nil)
    showSettings()
    if let origin { settings?.setFrameOrigin(origin) }
    oldWindow?.close()
  }

  private func addPresentationControls(to window: NSWindow) {
    func add(_ title: String, _ options: [String], _ values: [String], _ key: String,
      _ action: Selector, x: CGFloat) {
      let label = NSTextField(labelWithString: title)
      label.frame = NSRect(x: x, y: 566, width: 190, height: 20)
      let button = NSPopUpButton(frame: NSRect(x: x - 4, y: 534, width: 196, height: 28))
      button.addItems(withTitles: options)
      button.selectItem(at: values.firstIndex(of: prefs.string(forKey: key) ?? "") ?? 0)
      button.target = self
      button.action = action
      window.contentView?.addSubview(label)
      window.contentView?.addSubview(button)
    }
    let system = ui("跟随系统", "System")
    add(ui("外观", "Appearance"), [system, ui("浅色", "Light"), ui("深色", "Dark")],
      appearanceOptions, Interface.appearanceKey, #selector(chooseAppearance(_:)), x: 24)
    add(ui("语言", "Language"), [system, "简体中文", "English"],
      languageOptions, Interface.languageKey, #selector(chooseLanguage(_:)), x: 234)
  }

  @objc private func showSettings() {
    if settings == nil {
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 444, height: 640),
        styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
      window.title =
        appName + " "
        + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
          ?? "1.0")
      window.isReleasedWhenClosed = false
      window.delegate = self
      addPresentationControls(to: window)
      let automatic = NSButton(
        checkboxWithTitle: ui("每天自动检查更新", "Automatically check for updates daily"),
        target: self, action: #selector(setAutomaticUpdates(_:)))
      automatic.state = updates.automatic ? .on : .off
      automatic.frame = NSRect(x: 22, y: 594, width: 402, height: 24)
      automatic.toolTip = ui("仅查询 GitHub 正式版，手动下载和安装。", "Checks GitHub releases only. Download and installation are manual.")
      window.contentView?.addSubview(automatic)
      openButton.title = ui("在访达中打开", "Open in Finder")
      desktopDrops.title = ui("在整个桌面识别文件拖入", "Accept file drops across the desktop")
      resetDropPath.title = ui("恢复默认", "Reset")
      resetSearchShortcut.title = resetDropPath.title
      clearShortcut.title = ui("清除", "Clear")
      clearSearchShortcut.title = clearShortcut.title
      let title = NSTextField(labelWithString: ui("桌面文件夹", "Desktop Folder"))
      title.font = .systemFont(ofSize: 17, weight: .semibold)
      title.frame = NSRect(x: 24, y: 263, width: 240, height: 26)
      let chooseButton = NSButton(title: ui("选择文件夹…", "Choose Folder…"), target: self, action: #selector(choose))
      chooseButton.frame = NSRect(x: 270, y: 258, width: 156, height: 34)
      pathLabel.font = .systemFont(ofSize: 13)
      pathLabel.textColor = .secondaryLabelColor
      pathLabel.lineBreakMode = .byTruncatingMiddle
      pathLabel.frame = NSRect(x: 24, y: 229, width: 396, height: 24)
      desktopDrops.target = self
      desktopDrops.action = #selector(setDesktopDrops)
      desktopDrops.frame = NSRect(x: 22, y: 196, width: 390, height: 23)
      let hint = NSTextField(labelWithString: ui("仅适用于列表外的桌面空白处。默认存入当前浏览的文件夹。", "Drops outside the list go to the current folder by default."))
      hint.font = .systemFont(ofSize: 12)
      hint.textColor = .secondaryLabelColor
      hint.frame = NSRect(x: 42, y: 171, width: 382, height: 20)
      dropPath.lineBreakMode = .byTruncatingMiddle
      dropPath.frame = NSRect(x: 42, y: 145, width: 378, height: 20)
      let chooseDrop = NSButton(title: ui("选择拖入目录…", "Drop Folder…"), target: self, action: #selector(chooseDropPath))
      chooseDrop.frame = NSRect(x: 35, y: 104, width: 138, height: 34)
      resetDropPath.target = self
      resetDropPath.action = #selector(clearDropPath)
      resetDropPath.frame = NSRect(x: 174, y: 104, width: 102, height: 34)
      login.target = self
      login.action = #selector(setLogin)
      login.frame = NSRect(x: 22, y: 72, width: 390, height: 23)
      finderMove.target = self
      finderMove.action = #selector(setFinderMove)
      finderMove.toolTip = ui("在访达文件区或 DeskFolder 按 ⌃X 或 ⌘X，到访达或 DeskFolder 的目标位置按 ⌘V。需要辅助功能。访达的剪切快捷键请只交给一个工具处理。", "Cut with ⌃X or ⌘X in Finder or DeskFolder, then press ⌘V at the destination. Requires Accessibility access. Use only one Finder cut utility at a time.")
      finderMove.frame = NSRect(x: 22, y: 128, width: 407, height: 23)
      finderStatus.font = .systemFont(ofSize: 12)
      finderStatus.textColor = .secondaryLabelColor
      finderStatus.lineBreakMode = .byTruncatingTail
      finderStatus.frame = NSRect(x: 42, y: 103, width: 390, height: 21)
      for control in [title, chooseButton, pathLabel, desktopDrops, hint, dropPath, chooseDrop,
        resetDropPath] as [NSView] { control.frame.origin.y += 56 }
      for control in [title, chooseButton, pathLabel, desktopDrops, hint, dropPath, chooseDrop,
        resetDropPath, finderMove, finderStatus, login] as [NSView] { control.frame.origin.y += 103 }
      hoverReveal.target = self
      hoverReveal.action = #selector(setHoverReveal(_:))
      hoverReveal.frame = NSRect(x: 22, y: 142, width: 407, height: 23)
      let shortcutLabel = NSTextField(labelWithString: ui("显示或隐藏桌面的快捷键", "Show or hide desktop"))
      shortcutLabel.frame = NSRect(x: 24, y: 115, width: 395, height: 19)
      recordShortcut.target = self
      recordShortcut.action = #selector(beginShortcutRecording(_:))
      recordShortcut.frame = NSRect(x: 17, y: 79, width: 140, height: 34)
      clearShortcut.target = self
      clearShortcut.action = #selector(removeVisibilityShortcut)
      clearShortcut.frame = NSRect(x: 157, y: 79, width: 70, height: 34)
      shortcutStatus.font = .systemFont(ofSize: 12)
      shortcutStatus.textColor = .secondaryLabelColor
      shortcutStatus.lineBreakMode = .byTruncatingTail
      shortcutStatus.frame = NSRect(x: 24, y: 59, width: 395, height: 20)
      let searchShortcutLabel = NSTextField(labelWithString: ui("搜索快捷键（图标和列表通用）", "Search in icon and list views"))
      searchShortcutLabel.frame = NSRect(x: 24, y: 112, width: 395, height: 19)
      recordSearchShortcut.target = self
      recordSearchShortcut.action = #selector(beginShortcutRecording(_:))
      recordSearchShortcut.frame = NSRect(x: 17, y: 76, width: 140, height: 34)
      clearSearchShortcut.target = self
      clearSearchShortcut.action = #selector(removeSearchShortcut)
      clearSearchShortcut.frame = NSRect(x: 157, y: 76, width: 70, height: 34)
      resetSearchShortcut.target = self
      resetSearchShortcut.action = #selector(restoreSearchShortcut)
      resetSearchShortcut.frame = NSRect(x: 227, y: 76, width: 95, height: 34)
      searchShortcutStatus.font = .systemFont(ofSize: 12)
      searchShortcutStatus.textColor = .secondaryLabelColor
      searchShortcutStatus.lineBreakMode = .byTruncatingTail
      searchShortcutStatus.frame = NSRect(x: 24, y: 56, width: 395, height: 20)
      for control in [title, chooseButton, pathLabel, desktopDrops, hint, dropPath, chooseDrop,
        resetDropPath, finderMove, finderStatus, login, hoverReveal, shortcutLabel, recordShortcut,
        clearShortcut, shortcutStatus] as [NSView] { control.frame.origin.y += 80 }
      openButton.target = self
      openButton.action = #selector(open)
      openButton.frame = NSRect(x: 17, y: 17, width: 138, height: 34)
      visibility.target = self
      visibility.action = #selector(toggle)
      visibility.frame = NSRect(x: 272, y: 17, width: 154, height: 34)
      visibility.keyEquivalent = "\r"
      for view in [title, chooseButton, pathLabel, desktopDrops, hint, dropPath, chooseDrop,
        resetDropPath, finderMove, finderStatus, login, hoverReveal, shortcutLabel, recordShortcut,
        clearShortcut, shortcutStatus, searchShortcutLabel, recordSearchShortcut, clearSearchShortcut,
        resetSearchShortcut, searchShortcutStatus, openButton, visibility] as [NSView]
      {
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

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    showSettings()
    return true
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
  func applicationWillTerminate(_ notification: Notification) {
    updates.stop()
    if let searchKeyMonitor { NSEvent.removeMonitor(searchKeyMonitor) }
    searchKeyMonitor = nil
    if let shortcutMonitor { NSEvent.removeMonitor(shortcutMonitor) }
    shortcutMonitor = nil
    visibilityHotKey = nil
    hoverRevealTimer?.invalidate()
    hoverRevealTimer = nil
    resetInboxSurfaces()
  }
  @objc private func quit() { NSApp.terminate(nil) }
}

extension DeskFolderApp {
  func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    canvas?.draggingEntered(sender) ?? []
  }
  func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    canvas?.draggingUpdated(sender) ?? []
  }
  func draggingExited(_ sender: NSDraggingInfo?) { canvas?.draggingExited(sender) }
  func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
    canvas?.prepareForDragOperation(sender) ?? false
  }
  func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    canvas?.performDragOperation(sender) ?? false
  }
  func draggingEnded(_ sender: NSDraggingInfo) {
    canvas?.draggingEnded(sender)
    inboxDragCancelled = CGEventSource.buttonState(.combinedSessionState, button: .left)
    endInboxDrag()
  }
}
