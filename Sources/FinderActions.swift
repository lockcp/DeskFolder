import AppKit
import Carbon

extension DesktopView {
  static let serviceTypes: [NSPasteboard.PasteboardType] = [
    .fileURL, NSPasteboard.PasteboardType("NSFilenamesPboardType"),
  ]

  func writeServiceSelection(
    _ urls: [URL], to pasteboard: NSPasteboard, types: [NSPasteboard.PasteboardType]
  ) -> Bool {
    guard !urls.isEmpty else { return false }
    let legacy = Self.serviceTypes[1]
    pasteboard.clearContents()
    var written = false
    if types.contains(.fileURL) {
      written = pasteboard.writeObjects(urls as [NSURL])
    }
    if types.contains(legacy) {
      written = pasteboard.setPropertyList(urls.map(\.path), forType: legacy) || written
    }
    return written
  }

  private struct ApplicationChoice {
    let application: URL
    let files: [URL]
    var openDirectories = false
  }

  func appendOpenWith(to menu: NSMenu, urls: [URL]) {
    guard let first = urls.first else { return }
    let workspace = NSWorkspace.shared
    var candidates = workspace.urlsForApplications(toOpen: first)
    for file in urls.dropFirst() {
      guard !candidates.isEmpty else { return }
      let supported = Set(workspace.urlsForApplications(toOpen: file))
      candidates.removeAll { !supported.contains($0) }
    }
    guard !candidates.isEmpty else { return }

    let choices = NSMenu()
    let defaultApp = workspace.urlForApplication(toOpen: first)
    for app in candidates {
      let name = FileManager.default.displayName(atPath: app.path)
      let title = app == defaultApp ? name + ui("（默认）", " (default)") : name
      let item = choices.addItem(
        withTitle: title, action: #selector(openWithApplication(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = ApplicationChoice(application: app, files: urls)
      let icon = workspace.icon(forFile: app.path)
      icon.size = NSSize(width: 16, height: 16)
      item.image = icon
    }
    let openWith = menu.addItem(withTitle: ui("打开方式", "Open With"), action: nil, keyEquivalent: "")
    openWith.image = menuSymbol("app.badge")
    openWith.submenu = choices
  }

  private func qspaceApplication() -> (name: String, url: URL)? {
    let workspace = NSWorkspace.shared
    for (name, identifier) in [
      ("QSpace Pro", "com.jinghaoshe.qspace.pro"), ("QSpace", "com.jinghaoshe.qspace"),
    ] {
      if let url = workspace.urlForApplication(withBundleIdentifier: identifier) {
        return (name, url)
      }
    }
    return nil
  }

  func appendThirdPartyActions(to menu: NSMenu, urls: [URL]) -> NSMenuItem? {
    guard !urls.isEmpty else { return nil }
    let qspace = qspaceApplication()
    let services = NSApp.servicesMenu
    guard qspace != nil || services != nil else { return nil }
    menu.addItem(.separator())
    if let qspace {
      let item = menu.addItem(
        withTitle: ui("用 \(qspace.name) 打开", "Open in \(qspace.name)"), action: #selector(openWithApplication(_:)),
        keyEquivalent: "")
      item.target = self
      let icon = NSWorkspace.shared.icon(forFile: qspace.url.path)
      icon.size = NSSize(width: 16, height: 16)
      item.image = icon
      item.representedObject = ApplicationChoice(
        application: qspace.url, files: urls, openDirectories: true)
    }
    guard let services else { return nil }
    let item = menu.addItem(withTitle: ui("系统服务", "Services"), action: nil, keyEquivalent: "")
    item.image = menuSymbol("gearshape")
    item.submenu = services
    return item
  }

  @objc private func openWithApplication(_ sender: NSMenuItem) {
    guard let choice = sender.representedObject as? ApplicationChoice else { return }
    var files = choice.files
    if choice.openDirectories {
      var seen = Set<URL>()
      files = files.map { url in
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
          ? url : url.deletingLastPathComponent()
      }.filter { seen.insert($0).inserted }
    }
    NSWorkspace.shared.open(
      files, withApplicationAt: choice.application,
      configuration: NSWorkspace.OpenConfiguration()
    ) { _, error in
      if let error { DispatchQueue.main.async { NSApp.presentError(error) } }
    }
  }

  func presentFileInformation(_ urls: [URL]) {
    guard !urls.isEmpty else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      let source = """
        on showfileinformation(filePaths)
            tell application "/System/Library/CoreServices/Finder.app"
                repeat with filePath in filePaths
                    set selectedItem to (POSIX file (contents of filePath)) as alias
                    open information window of selectedItem
                end repeat
                activate
            end tell
        end showfileinformation
        """
      guard let script = NSAppleScript(source: source) else {
        self.showFileMessage(ui("无法准备 Finder 的显示简介操作", "Could not prepare Finder’s Get Info command"))
        return
      }
      let paths = NSAppleEventDescriptor.list()
      for (index, url) in urls.enumerated() {
        paths.insert(NSAppleEventDescriptor(string: url.path), at: index + 1)
      }
      let arguments = NSAppleEventDescriptor.list()
      arguments.insert(paths, at: 1)
      let request = NSAppleEventDescriptor(
        eventClass: AEEventClass(kASAppleScriptSuite),
        eventID: AEEventID(kASSubroutineEvent), targetDescriptor: nil,
        returnID: AEReturnID(kAutoGenerateReturnID),
        transactionID: AETransactionID(kAnyTransactionID))
      request.setParam(
        NSAppleEventDescriptor(string: "showfileinformation"),
        forKeyword: AEKeyword(keyASSubroutineName))
      request.setParam(arguments, forKeyword: AEKeyword(keyDirectObject))
      var error: NSDictionary?
      script.executeAppleEvent(request, error: &error)
      if let error {
        if error[NSAppleScript.errorNumber] as? Int == -1743 {
          self.showFileMessage(ui("请在系统设置的「隐私与安全性 → 自动化」中允许 DeskFolder 控制 Finder", "Allow DeskFolder to control Finder in System Settings → Privacy & Security → Automation."))
        } else {
          let detail = error[NSAppleScript.errorMessage] as? String ?? ui("未知错误", "Unknown error")
          self.showFileMessage(ui("Finder 未能显示简介。\(detail)", "Finder could not show info. \(detail)"))
        }
      }
    }
  }
}
