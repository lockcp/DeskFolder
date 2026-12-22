import AppKit
import ApplicationServices

/// Handles Finder file shortcuts through a single, process-scoped event tap.
final class FinderPasteBridge {
  static let preference = "DeskFolderFinderMoveOnPaste"
  private var port: CFMachPort?
  private var source: CFRunLoopSource?
  private let pid: pid_t
  private let canCut: () -> Bool
  private let cut: ([URL], Int) -> Void
  private var activity: NSObjectProtocol?
  private var request: UUID?
  private var selectionBaseline: Int?
  private var unconfirmedGeneration: Int?
  private let marker = Int64.random(in: 1...Int64.max)
  private var pasteInFinderAfterSelection = false
  private var pasteInDesktopAfterSelection: (() -> Void)?
  var copyStarted: (() -> Void)?
  var validatePaste: (() -> Bool)?
  var moveSent: (() -> Void)?
  var canRoutePaste: (() -> Bool)?
  private var isFrontmost: Bool {
    NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
  }
  var report: ((String) -> Void)?
  var isReady: Bool {
    guard let port else { return false }
    return CFMachPortIsValid(port) && CGEvent.tapIsEnabled(tap: port)
  }
  var matchesFinder: Bool {
    NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.finder"
  }

  private var canFinishSelection: Bool {
    guard let front = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return false }
    return front == pid || front == ProcessInfo.processInfo.processIdentifier
  }

  func cancelPendingCopyUnlessAtDestination() {
    if !canFinishSelection { cancelPendingCopy(suppressDesktopPaste: true) }
  }

  func cancelPendingCopy(suppressDesktopPaste: Bool = false) {
    if suppressDesktopPaste, let selectionBaseline { unconfirmedGeneration = selectionBaseline }
    if !suppressDesktopPaste { unconfirmedGeneration = nil }
    request = nil
    selectionBaseline = nil
    pasteInFinderAfterSelection = false
    pasteInDesktopAfterSelection = nil
  }

  func blocksDesktopPaste(generation: Int) -> Bool {
    generation == (selectionBaseline ?? unconfirmedGeneration)
  }

  func enqueueDesktopPaste(generation: Int, action: @escaping () -> Void) -> Bool {
    guard request != nil, selectionBaseline == generation else { return false }
    pasteInDesktopAfterSelection = action
    return true
  }

  private var lastForwarded: (generation: Int, time: TimeInterval)?

  static var enabled: Bool {
    UserDefaults.standard.bool(forKey: preference) && AXIsProcessTrusted()
  }

  init?(cut: @escaping ([URL], Int) -> Void, canCut: @escaping () -> Bool) {
    guard Self.enabled, let finder = NSRunningApplication.runningApplications(
      withBundleIdentifier: "com.apple.finder").first(where: { !$0.isTerminated })
    else { return nil }
    pid = finder.processIdentifier
    self.canCut = canCut
    self.cut = cut
    guard let tap = CGEvent.tapCreateForPid(
      pid: pid, place: .headInsertEventTap, options: .defaultTap,
      eventsOfInterest: 1 << CGEventType.keyDown.rawValue,
      callback: { _, type, event, context in
        guard let context else { return .passUnretained(event) }
        let bridge = Unmanaged<FinderPasteBridge>.fromOpaque(context).takeUnretainedValue()
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
          if type == .tapDisabledByTimeout, let port = bridge.port {
            CGEvent.tapEnable(tap: port, enable: true)
            bridge.report?(ui("快捷键响应超时，请重试", "Shortcut timed out. Try again."))
          } else {
            bridge.stop()
            bridge.report?(ui("系统已暂停快捷键，请重新开启访达文件剪切", "Shortcuts paused. Re-enable Finder cut."))
          }
        } else if type == .keyDown,
          event.getIntegerValueField(.eventSourceUserData) != bridge.marker {
          if FinderPasteBridge.isCopy(event) {
            bridge.cancelPendingCopy()
            // Retire any previous cut before Finder processes a new ordinary copy.
            DispatchQueue.main.async { [weak bridge] in bridge?.copyStarted?() }
          } else if FinderPasteBridge.isCut(event) {
            return bridge.capture(event)
          } else if FinderPasteBridge.isPaste(event) {
            return bridge.route(event)
          }
        }
        return .passUnretained(event)
      }, userInfo: Unmanaged.passUnretained(self).toOpaque())
    else { return nil }
    guard let loopSource = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
      CFMachPortInvalidate(tap)
      return nil
    }
    port = tap
    source = loopSource
    CFRunLoopAddSource(CFRunLoopGetMain(), loopSource, .commonModes)
    activity = ProcessInfo.processInfo.beginActivity(
      options: .userInitiatedAllowingIdleSystemSleep,
      reason: "Keep Finder file shortcuts responsive while DeskFolder is in the background")
  }

  deinit { stop() }

  func stop() {
    if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
    if let port { CFMachPortInvalidate(port) }
    cancelPendingCopy()
    source = nil
    port = nil
    if let activity { ProcessInfo.processInfo.endActivity(activity) }
    activity = nil
  }

  static func isPaste(_ event: CGEvent) -> Bool {
    event.getIntegerValueField(.keyboardEventKeycode) == 9 &&
      event.flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift, .maskSecondaryFn]) == .maskCommand
  }

  static func isCut(_ event: CGEvent) -> Bool {
    let flags = event.flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift, .maskSecondaryFn])
    return event.getIntegerValueField(.keyboardEventKeycode) == 7 && (flags == .maskControl || flags == .maskCommand)
  }

  static func isCopy(_ event: CGEvent) -> Bool {
    event.getIntegerValueField(.keyboardEventKeycode) == 8 && event.flags.contains(.maskCommand)
  }

  // Recreate both halves of the shortcut. Mutating the virtual key alone can
  // leave the original X character in AppKit's key equivalent.
  static func shortcut(_ key: CGKeyCode, flags: CGEventFlags, marker: Int64) -> [CGEvent]? {
    guard let down = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true),
      let up = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false) else { return nil }
    for event in [down, up] {
      event.flags = flags
      event.setIntegerValueField(.eventSourceUserData, value: marker)
    }
    return [down, up]
  }

  private func send(_ key: CGKeyCode, flags: CGEventFlags) -> Bool {
    guard isFrontmost, Self.enabled, let events = Self.shortcut(key, flags: flags, marker: marker)
    else { return false }
    for event in events { event.postToPid(pid) }
    return true
  }

  private func route(_ event: CGEvent) -> Unmanaged<CGEvent>? {
    guard port != nil, isFrontmost else { return .passUnretained(event) }
    if request != nil {
      if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 { pasteInFinderAfterSelection = true }
      return nil
    }
    guard canRoutePaste?() == true else { return .passUnretained(event) }
    if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 { schedulePaste() }
    return nil
  }

  private func schedulePaste() {
    let generation = NSPasteboard.general.changeCount
    let now = ProcessInfo.processInfo.systemUptime
    if let lastForwarded, lastForwarded.generation == generation, now - lastForwarded.time < 0.35 { return }
    lastForwarded = (generation, now)
    DispatchQueue.main.async { [weak self] in
      guard let self, self.port != nil, self.isFrontmost, Self.enabled,
        NSPasteboard.general.changeCount == generation else { return }
      switch self.focus() {
      case .text:
        _ = self.send(9, flags: .maskCommand)
      case .files:
        guard self.canRoutePaste?() == true, self.validatePaste?() == true,
          self.send(9, flags: [.maskAlternate, .maskCommand]) else {
          self.report?(ui("无法确认原文件或目标，请重新剪切", "Source or destination could not be verified. Cut again."))
          return
        }
        self.moveSent?()
      case .unknown:
        self.report?(ui("未确认访达文件区，请直接按 ⌥⌘V 移动", "Finder focus unclear. Use ⌥⌘V to move."))
      }
    }
  }

  private func capture(_ event: CGEvent) -> Unmanaged<CGEvent>? {
    guard port != nil, isFrontmost else { return .passUnretained(event) }
    guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return nil }
    let id = UUID()
    request = id
    pasteInFinderAfterSelection = false
    pasteInDesktopAfterSelection = nil
    let originalFlags = event.flags
    let generation = NSPasteboard.general.changeCount
    selectionBaseline = generation
    unconfirmedGeneration = nil
    DispatchQueue.main.async { [weak self] in
      self?.captureSelection(id: id, generation: generation, originalFlags: originalFlags)
    }
    return nil
  }

  private func captureSelection(id: UUID, generation: Int, originalFlags: CGEventFlags) {
    guard request == id else { return }
    guard isFrontmost, Self.enabled else {
      cancelPendingCopy(suppressDesktopPaste: true)
      return
    }
    let focus: AXUIElement
    switch self.focus() {
    case .text, .unknown:
      // Restore the original text shortcut outside the event-tap callback.
      let shouldPaste = pasteInFinderAfterSelection
      cancelPendingCopy()
      _ = send(7, flags: originalFlags)
      if shouldPaste { _ = send(9, flags: .maskCommand) }
      return
    case .files(let element): focus = element
    }
    guard canCut(), NSPasteboard.general.changeCount == generation else {
      cancelPendingCopy(suppressDesktopPaste: true)
      report?(ui("剪贴板或访达状态变化，请重新剪切", "Clipboard or Finder changed. Cut again."))
      return
    }
    copyStarted?()
    // Read the actual Finder selection. A clipboard revision is not evidence of
    // which app wrote it, or whether Finder supplied every selected item.
    let selection = accessibilitySelection(from: focus) ?? automationSelection()
    guard request == id else { return }
    guard canFinishSelection, Self.enabled, canCut(),
      NSPasteboard.general.changeCount == generation else {
      cancelPendingCopy(suppressDesktopPaste: true)
      report?(ui("剪贴板或访达状态变化，请重新剪切", "Clipboard or Finder changed. Cut again."))
      return
    }
    switch selection {
    case .files(let urls):
      let shouldPasteInFinder = pasteInFinderAfterSelection
      let pasteInDesktop = pasteInDesktopAfterSelection
      cancelPendingCopy()
      cut(urls, generation)
      if canRoutePaste?() == true {
        if isFrontmost {
          if shouldPasteInFinder { schedulePaste() }
        } else {
          pasteInDesktop?()
        }
      } else {
        unconfirmedGeneration = generation
      }
    case .unavailable(let message):
      cancelPendingCopy(suppressDesktopPaste: true)
      report?(message)
    }
  }

  private enum SelectionResult {
    case files([URL])
    case unavailable(String)
  }

  private enum Focus { case text, files(AXUIElement), unknown }

  private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var result: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success
    else { return nil }
    return result
  }

  private func element(_ value: CFTypeRef?) -> AXUIElement? {
    guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    return (value as! AXUIElement)
  }

  private func focus() -> Focus {
    let finder = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(finder, 0.12)
    guard let focus = element(attribute(finder, kAXFocusedUIElementAttribute)) else { return .unknown }
    AXUIElementSetMessagingTimeout(focus, 0.12)
    guard let role = attribute(focus, kAXRoleAttribute) as? String else { return .unknown }
    if ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role)
      || attribute(focus, "AXEditable") as? Bool == true
      || attribute(focus, kAXSelectedTextRangeAttribute) != nil { return .text }
    if let window = element(attribute(finder, kAXFocusedWindowAttribute)) {
      if attribute(window, kAXModalAttribute) as? Bool == true ||
        attribute(window, kAXRoleAttribute) as? String == "AXSheet" { return .unknown }
    }
    return Self.acceptsFileRole(role) ? .files(focus) : .unknown
  }

  private func accessibilitySelection(from focus: AXUIElement) -> SelectionResult? {
    // Finder list, column and icon views expose different selection attributes.
    // Accept a representation only when each selected element has a file URL.
    let deadline = ProcessInfo.processInfo.systemUptime + 0.12
    var container = focus
    for _ in 0..<5 {
      guard ProcessInfo.processInfo.systemUptime < deadline else { return nil }
      AXUIElementSetMessagingTimeout(container, 0.04)
      if let identifier = attribute(container, kAXIdentifierAttribute) as? String,
        identifier.localizedCaseInsensitiveContains("sidebar") {
        return .unavailable(ui("请在访达文件区选中文件", "Select files in Finder."))
      }
      for name in [kAXSelectedRowsAttribute as String, kAXSelectedChildrenAttribute as String] {
        guard let selected = attribute(container, name) as? [AXUIElement], !selected.isEmpty
        else { continue }
        var urls = [URL]()
        for item in selected {
          guard ProcessInfo.processInfo.systemUptime < deadline else { return nil }
          AXUIElementSetMessagingTimeout(item, 0.04)
          let raw = attribute(item, kAXURLAttribute)
          guard let url = raw as? URL ?? (raw as? String).flatMap(URL.init(string:)),
            BrowserDrop.localFile(url) else { return nil }
          urls.append(url)
        }
        return Self.validatedSelection(urls).map(SelectionResult.files)
      }
      guard let parent = element(attribute(container, kAXParentAttribute)) else { break }
      container = parent
    }
    return nil
  }

  // Finder returns the selected items' own URLs. Do not coerce them to aliases
  // because the file being selected can itself be an alias or a symbolic link.
  private lazy var selectionScript = NSAppleScript(source: """
    with timeout of 2 seconds
      tell application "/System/Library/CoreServices/Finder.app"
        set picked to get selection
        set paths to {}
        repeat with pickedItem in picked
          set end of paths to (get URL of (contents of pickedItem))
        end repeat
        return paths
      end tell
    end timeout
    """)

  private func automationSelection() -> SelectionResult {
    var error: NSDictionary?
    guard let script = selectionScript else { return .unavailable(ui("无法读取访达选区", "Unable to read Finder selection.")) }
    let result = script.executeAndReturnError(&error)
    if let error {
      let code = error[NSAppleScript.errorNumber] as? Int
      if code == -1743 || code == -1744 {
        return .unavailable(ui("请在隐私与安全性 → 自动化中允许 DeskFolder 控制访达", "Allow DeskFolder to control Finder in Privacy & Security → Automation."))
      }
      return .unavailable(ui("无法读取完整访达选区，请重新选择文件", "Incomplete Finder selection. Select the files again."))
    }
    let count = result.numberOfItems
    guard count > 0 else { return .unavailable(ui("访达没有选中的文件", "No files selected in Finder.")) }
    var urls = [URL]()
    for index in 1...count {
      guard let text = result.atIndex(index)?.stringValue, let url = URL(string: text) else {
        return .unavailable(ui("访达选区中有无法读取的项目", "Some selected items cannot be read."))
      }
      urls.append(url)
    }
    guard let validated = Self.validatedSelection(urls) else {
      return .unavailable(ui("访达选区中有无法移动的项目", "Some selected items cannot be moved."))
    }
    return .files(validated)
  }

  static func validatedSelection(_ urls: [URL]) -> [URL]? {
    guard !urls.isEmpty, urls.allSatisfy(BrowserDrop.localFile),
      Set(urls.map { $0.standardizedFileURL.path }).count == urls.count else { return nil }
    return urls
  }

  static func acceptsFileRole(_ name: String) -> Bool {
    ["AXWindow", "AXApplication", "AXList", "AXTable", "AXOutline", "AXBrowser", "AXScrollArea",
      "AXGroup", "AXRow", "AXCell", "AXImage", "AXIcon", "AXLayoutArea", "AXGrid", "AXLayoutItem",
      "AXSplitGroup", "AXColumn", "AXCollection"].contains(name)
  }
}
