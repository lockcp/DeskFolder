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
  private var copyBaseline: Int?
  private var unconfirmedBaseline: Int?
  private let marker = Int64.random(in: 1...Int64.max)
  private var pasteAfterCopy = false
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

  func cancelPendingCopy(suppressDesktopPaste: Bool = false) {
    if suppressDesktopPaste, let copyBaseline { unconfirmedBaseline = copyBaseline }
    if !suppressDesktopPaste { unconfirmedBaseline = nil }
    request = nil
    copyBaseline = nil
    pasteAfterCopy = false
  }

  func blocksDesktopPaste(generation: Int) -> Bool {
    guard let baseline = copyBaseline ?? unconfirmedBaseline else { return false }
    return generation == baseline || generation == (baseline &+ 1)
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
            bridge.report?("快捷键响应超时，请重试")
          } else {
            bridge.stop()
            bridge.report?("系统已暂停快捷键，请重新开启访达文件剪切")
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
      if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 { pasteAfterCopy = true }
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
          self.report?("无法确认原文件或目标，请重新剪切")
          return
        }
        self.moveSent?()
      case .unknown:
        self.report?("未确认访达文件区，请直接按 ⌥⌘V 移动")
      }
    }
  }

  private func capture(_ event: CGEvent) -> Unmanaged<CGEvent>? {
    guard port != nil, isFrontmost else { return .passUnretained(event) }
    guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return nil }
    let id = UUID()
    request = id
    pasteAfterCopy = false
    let originalFlags = event.flags
    let generation = NSPasteboard.general.changeCount
    copyBaseline = generation
    unconfirmedBaseline = nil
    DispatchQueue.main.async { [weak self] in
      guard let self, self.request == id else { return }
      guard self.isFrontmost, Self.enabled else {
        self.cancelPendingCopy(suppressDesktopPaste: true)
        return
      }
      switch self.focus() {
      case .text, .unknown:
        // Restore the original text shortcut outside the event-tap callback.
        let shouldPaste = self.pasteAfterCopy
        self.cancelPendingCopy()
        _ = self.send(7, flags: originalFlags)
        if shouldPaste { _ = self.send(9, flags: .maskCommand) }
        return
      case .files: break
      }
      guard self.canCut(), NSPasteboard.general.changeCount == generation else {
        self.cancelPendingCopy(suppressDesktopPaste: true)
        self.report?("剪贴板或访达状态变化，请重新剪切")
        return
      }
      self.copyStarted?()
      guard self.send(8, flags: .maskCommand) else {
        self.cancelPendingCopy(suppressDesktopPaste: true)
        self.report?("无法向访达发送复制，请检查辅助功能")
        return
      }
      self.readCopy(id: id, previous: generation,
        deadline: ProcessInfo.processInfo.systemUptime + 0.8)
    }
    return nil
  }

  private func readCopy(id: UUID, previous: Int, deadline: TimeInterval) {
    guard request == id else { return }
    guard port != nil, Self.enabled, canCut(), isFrontmost else {
      cancelPendingCopy(suppressDesktopPaste: true)
      return
    }
    let board = NSPasteboard.general
    let generation = board.changeCount
    if generation == previous && ProcessInfo.processInfo.systemUptime < deadline {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.012) { [weak self] in
        self?.readCopy(id: id, previous: previous, deadline: deadline)
      }
      return
    }
    let shouldPaste = pasteAfterCopy
    // Finder takes ownership when handling Copy. Reject multiple writes instead
    // of guessing which copy currently owns the pasteboard.
    guard generation == (previous &+ 1) else {
      cancelPendingCopy(suppressDesktopPaste: true)
      report?("未确认访达剪切，请重新选择文件")
      return
    }
    let urls = BrowserDrop.directFiles(board)
    guard isFrontmost, !urls.isEmpty, board.changeCount == generation else {
      cancelPendingCopy(suppressDesktopPaste: true)
      report?("访达未复制本地文件，请重新选择")
      return
    }
    cancelPendingCopy()
    cut(urls, generation)
    if canRoutePaste?() == true {
      if shouldPaste { schedulePaste() }
    } else {
      unconfirmedBaseline = previous
    }
  }

  private enum Focus { case text, files, unknown }

  private func focus() -> Focus {
    let finder = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(finder, 0.12)
    func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
      var result: CFTypeRef?
      guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success
      else { return nil }
      return result
    }
    guard let element = value(finder, kAXFocusedUIElementAttribute),
      CFGetTypeID(element) == AXUIElementGetTypeID() else { return .unknown }
    let focus = element as! AXUIElement
    AXUIElementSetMessagingTimeout(focus, 0.12)
    guard let role = value(focus, kAXRoleAttribute) as? String else { return .unknown }
    if ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role)
      || value(focus, "AXEditable") as? Bool == true
      || value(focus, kAXSelectedTextRangeAttribute) != nil { return .text }
    if let raw = value(finder, kAXFocusedWindowAttribute), CFGetTypeID(raw) == AXUIElementGetTypeID() {
      let window = raw as! AXUIElement
      if value(window, kAXModalAttribute) as? Bool == true ||
        value(window, kAXRoleAttribute) as? String == "AXSheet" { return .unknown }
    }
    return Self.acceptsFileRole(role) ? .files : .unknown
  }

  static func acceptsFileRole(_ name: String) -> Bool {
    ["AXWindow", "AXApplication", "AXList", "AXTable", "AXOutline", "AXBrowser", "AXScrollArea",
      "AXGroup", "AXRow", "AXCell", "AXImage", "AXIcon", "AXLayoutArea", "AXGrid", "AXLayoutItem",
      "AXSplitGroup", "AXColumn", "AXCollection"].contains(name)
  }
}
