import AppKit
import Darwin
import Quartz

private final class ListScroller: NSScroller {
  override var isOpaque: Bool { false }
  static let hitWidth: CGFloat = 8

  // Keep AppKit's native tracking geometry, but let row clicks outside the thumb strip pass through.
  override func hitTest(_ point: NSPoint) -> NSView? {
    guard let parent = superview, abs(convert(point, from: parent).x - bounds.midX) < Self.hitWidth / 2
    else { return nil }
    return super.hitTest(point)
  }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func scrollWheel(with event: NSEvent) { superview?.scrollWheel(with: event) }

  override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}
  override func draw(_ dirtyRect: NSRect) { drawKnob() }

  override func drawKnob() {
    let hit = rect(for: .knob)
    let width: CGFloat = hitPart == .knob ? 6 : 4
    let knob = hit.insetBy(dx: max(0, (hit.width - width) / 2), dy: 1)
    guard !knob.isEmpty else { return }
    let radius = knob.width / 2
    surfaceInk.withAlphaComponent(hitPart == .knob ? 0.85 : 0.54).setFill()
    NSBezierPath(roundedRect: knob, xRadius: radius, yRadius: radius).fill()
  }
}

// A separate, non-interactive layer tree keeps drag feedback off the file list's draw path.
private final class InboxBadge: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  private let tile = CALayer()
  private let lid = CALayer()
  private let handle = CALayer()
  private let front = CALayer()
  private let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
  // The badge uses AppKit's unflipped coordinates. A negative angle lifts the left end.
  override var isFlipped: Bool { false }
  private static let closedLid = CGRect(x: 13, y: 36, width: 34, height: 6)
  private static let openAngle: CGFloat = -.pi / 7
  private static let rotation = "transform.rotation.z"

  init(rect: NSRect) {
    super.init(frame: Self.frame(for: rect))
    wantsLayer = true
    layer?.addSublayer(tile)
    tile.frame = CGRect(x: 0, y: 0, width: 60, height: 60)
    tile.cornerRadius = 16
    tile.cornerCurve = .continuous
    tile.borderWidth = 1
    tile.addSublayer(lid)
    let closed = Self.closedLid
    lid.bounds = CGRect(origin: .zero, size: closed.size)
    lid.anchorPoint = CGPoint(x: 1, y: 1)
    lid.position = CGPoint(x: closed.maxX, y: closed.maxY)
    lid.cornerRadius = 2
    tile.addSublayer(front)
    front.frame = CGRect(x: 16, y: 15, width: 28, height: 19)
    front.cornerRadius = 3
    handle.frame = CGRect(x: 9, y: 12, width: 10, height: 2)
    handle.cornerRadius = 1
    front.addSublayer(handle)
    updateColors()
    setAccessibilityLabel(ui("待整理", "Inbox"))
  }
  required init?(coder: NSCoder) { nil }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateColors()
  }
  private func updateColors() {
    tile.backgroundColor = surfacePaper.withAlphaComponent(lightSurface ? 0.85 : 0.62).cgColor
    tile.borderColor = surfaceInk.withAlphaComponent(0.27).cgColor
    lid.backgroundColor = surfaceInk.cgColor
    front.backgroundColor = surfaceInk.cgColor
    handle.backgroundColor = surfacePaper.cgColor
  }

  // DesktopView is flipped. The extra space above the tile is only for the incoming icon.
  static func frame(for rect: NSRect) -> NSRect {
    NSRect(x: rect.minX, y: rect.minY - 32, width: rect.width, height: rect.height + 32)
  }

  func setOpen(_ open: Bool, animated: Bool = true) {
    let visible = lid.presentation()?.transform ?? lid.transform
    let from = atan2(visible.m12, visible.m11)
    let to = open ? Self.openAngle : 0
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    lid.removeAnimation(forKey: Self.rotation)
    lid.transform = CATransform3DMakeRotation(to, 0, 0, 1)
    tile.borderColor = surfaceInk.withAlphaComponent(open ? 0.72 : 0.27).cgColor
    if animated && !reduceMotion && abs(to - from) > 0.001 {
      let motion = CABasicAnimation(keyPath: Self.rotation)
      motion.fromValue = from
      motion.toValue = to
      motion.duration = 0.15 * Double(abs((to - from) / Self.openAngle))
      motion.timingFunction = CAMediaTimingFunction(name: .easeOut)
      lid.add(motion, forKey: Self.rotation)
    }
    CATransaction.commit()
  }

  func receive(_ image: NSImage) {
    setAccessibilityLabel(ui("已收纳", "Filed"))
    if reduceMotion {
      let check = NSImageView(frame: NSRect(x: 37, y: 3, width: 20, height: 20))
      check.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: ui("已收纳", "Filed"))
      check.contentTintColor = surfaceInk
      addSubview(check)
    } else {
      // The receipt holds the same open angle until the icon has entered the box.
      setOpen(false, animated: false)
      let file = CALayer()
      file.bounds = CGRect(x: 0, y: 0, width: 36, height: 36)
      file.contents = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
      file.contentsGravity = .resizeAspect
      file.position = CGPoint(x: 30, y: 24)
      file.opacity = 0
      tile.insertSublayer(file, below: front)
      let now = CACurrentMediaTime()
      func animate(_ layer: CALayer, _ key: String, _ from: Any, _ to: Any,
        _ delay: Double, _ duration: Double) {
        let motion = CABasicAnimation(keyPath: key)
        motion.fromValue = from
        motion.toValue = to
        motion.beginTime = now + delay
        motion.duration = duration
        motion.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        motion.fillMode = .both
        motion.isRemovedOnCompletion = false
        layer.add(motion, forKey: key)
      }
      animate(file, "position", NSValue(point: NSPoint(x: 20, y: 73)), NSValue(point: file.position), 0, 0.28)
      animate(file, "transform.scale", 1, 0.22, 0, 0.28)
      animate(file, "opacity", 1, 0, 0.21, 0.07)
      animate(lid, Self.rotation, Self.openAngle, 0, 0.24, 0.14)
      animate(tile, "transform.scale", 1, 0.58, 0.43, 0.19)
      animate(tile, "opacity", 1, 0, 0.43, 0.19)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) { [weak self] in self?.removeFromSuperview() }
  }
}

private final class NameEditor: NSTextView {
  var finish: ((Bool) -> Void)?
  override func insertNewline(_ sender: Any?) { finish?(true) }
  override func insertNewlineIgnoringFieldEditor(_ sender: Any?) { finish?(true) }
  override func insertTab(_ sender: Any?) { finish?(true) }
  override func cancelOperation(_ sender: Any?) { finish?(false) }
  override func performKeyEquivalent(with e: NSEvent) -> Bool {
    if e.modifierFlags.contains(.command) {
      switch e.charactersIgnoringModifiers?.lowercased() {
      case "x":
        cut(nil)
        return true
      case "c":
        copy(nil)
        return true
      case "v":
        pasteAsPlainText(nil)
        return true
      case "a":
        selectAll(nil)
        return true
      default: break
      }
    }
    return super.performKeyEquivalent(with: e)
  }
  override func resignFirstResponder() -> Bool {
    let ok = super.resignFirstResponder()
    if ok {
      DispatchQueue.main.async { [weak self] in
        guard let self = self, self.window?.firstResponder !== self else { return }
        self.finish?(true)
      }
    }
    return ok
  }
}
final class DesktopView: NSView, NSDraggingSource, NSSearchFieldDelegate, QLPreviewPanelDataSource, QLPreviewPanelDelegate
{
  private var editor: NameEditor?
  private var editingURL: URL?
  private var keyboardItem: URL?
  private var renameCandidate: URL?
  private var renameTimer: Timer?
  private func cancelPendingRename() {
    renameCandidate = nil
    renameTimer?.invalidate()
    renameTimer = nil
  }
  private func scheduleRename(_ url: URL) {
    cancelPendingRename()
    renameTimer = Timer.scheduledTimer(
      withTimeInterval: NSEvent.doubleClickInterval + 0.06, repeats: false
    ) { [weak self] timer in
      guard let self = self, self.renameTimer === timer else { return }
      self.renameTimer = nil
      guard self.selection == [url], self.editor == nil, self.pressed == nil,
        self.window?.firstResponder === self,
        self.window?.isVisible == true, self.rects[url] != nil,
        NSEvent.pressedMouseButtons == 0
      else { return }
      self.renameItem()
    }
  }
  override func resignFirstResponder() -> Bool {
    cancelPendingRename()
    return super.resignFirstResponder()
  }
  private func nameRect(_ rect: NSRect) -> NSRect {
    if isListMode {
      let xs = columns
      let slot = visibleColumns.firstIndex(of: 0) ?? 0
      let x = treeIconX(rect) + 22
      return NSRect(x: x, y: rect.minY + 1, width: max(30, xs[slot + 1] - x - 5), height: 24)
    }
    return NSRect(x: rect.minX + 1, y: rect.minY + size + 5, width: rect.width - 2, height: 24)
  }
  private func nameHit(_ point: NSPoint, in rect: NSRect) -> Bool {
    let area =
      isListMode
      ? nameRect(rect)
      : NSRect(
        x: rect.minX, y: rect.minY + size + 4, width: rect.width, height: rect.height - size - 4)
    return area.contains(point)
  }
  private func updateEditor() {
    guard let u = editingURL, let field = editor else { return }
    guard let r = rects[u], !isListMode || listContent.intersects(nameRect(r)) else {
      endRename(false)
      return
    }
    let frame = nameRect(r)
    if frame != field.frame { field.frame = frame }
  }
  private func showItem(_ u: URL) {
    guard let i = urls.firstIndex(of: u) else { return }
    if isListMode {
      let y = CGFloat(i) * rowHeight
      scrollY = max(y + rowHeight - listContent.height, min(scrollY, y))
    } else {
      page = i / capacity
    }
    arrange()
  }
  @objc private func renameItem() {
    cancelPendingRename()
    guard selection.count == 1, let u = firstChosen, editor == nil else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self = self, self.selection == [u], self.editor == nil else { return }
      self.showItem(u)
      guard let r = self.rects[u], let host = self.window else { return }
      let field = NameEditor(frame: self.nameRect(r))
      field.isEditable = true
      field.isSelectable = true
      field.isRichText = false
      field.allowsUndo = true
      field.isAutomaticQuoteSubstitutionEnabled = false
      field.isAutomaticDashSubstitutionEnabled = false
      field.isAutomaticSpellingCorrectionEnabled = false
      field.font = .systemFont(ofSize: 13)
      field.textColor = .textColor
      field.drawsBackground = true
      field.backgroundColor = .textBackgroundColor
      field.wantsLayer = true
      field.layer?.cornerRadius = 5
      field.layer?.borderColor = NSColor.controlAccentColor.cgColor
      field.layer?.borderWidth = 1.5
      field.textContainerInset = NSSize(width: 2, height: 4)
      field.isVerticallyResizable = false
      field.isHorizontallyResizable = false
      field.textContainer?.widthTracksTextView = false
      field.textContainer?.containerSize = NSSize(width: 100000, height: 24)
      field.string = u.lastPathComponent
      field.finish = { [weak self, weak field] commit in
        guard let self = self, let field = field, field === self.editor else { return }
        self.endRename(commit, restore: self.window?.firstResponder === field)
      }
      self.editor = field
      self.editingURL = u
      self.addSubview(field, positioned: .above, relativeTo: nil)
      self.needsDisplay = true
      NSApp.activate(ignoringOtherApps: true)
      host.makeKey()
      guard host.makeFirstResponder(field), host.firstResponder === field else {
        self.endRename(false)
        self.showFileMessage(ui("编辑框未取得焦点，请重新选择项目", "Unable to focus the editor. Select the item again."))
        return
      }
      let name = u.lastPathComponent as NSString
      let stem = u.hasDirectoryPath ? name as String : name.deletingPathExtension
      field.setSelectedRange(NSRange(location: 0, length: (stem as NSString).length))
    }
  }
  private func endRename(_ commit: Bool, restore: Bool = true) {
    guard let field = editor, let u = editingURL else { return }
    let name = field.string
    editingURL = nil
    editor = nil
    field.finish = nil
    if restore { window?.makeFirstResponder(self) }
    field.removeFromSuperview()
    needsDisplay = true
    guard commit, name != u.lastPathComponent else { return }
    let oldRoot = folder
    let oldPoint = positions[u.lastPathComponent]
    let oldBranches = expandedPaths.filter { $0 == u.path || $0.hasPrefix(u.path + "/") }
    var before = stat()
    let valid = lstat(u.path, &before) == 0
    ops.rename(u, to: name) { [weak self] in
      guard let self = self, self.folder == oldRoot else { return }
      self.reload()
      let newPath = u.deletingLastPathComponent().appendingPathComponent(name).path
      let entries = self.searchField == nil ? self.urls : self.unfilteredURLs
      guard valid, let v = entries.first(where: { $0.path == newPath }) else { return }
      var after = stat()
      guard lstat(v.path, &after) == 0, after.st_dev == before.st_dev, after.st_ino == before.st_ino
      else { return }
      if !oldBranches.isEmpty {
        self.expandedPaths.subtract(oldBranches)
        for path in oldBranches {
          self.expandedPaths.insert(v.path + String(path.dropFirst(u.path.count)))
        }
        self.reload()
      }
      if u.deletingLastPathComponent().path == self.folder?.path {
        self.positions.removeValue(forKey: u.lastPathComponent)
        self.positions[name] = oldPoint
        UserDefaults.standard.set(self.positions, forKey: self.key)
      }
      guard self.urls.contains(v) else { return }
      self.selection = [v]
      self.anchor = v
      self.keyboardItem = v
      self.showItem(v)
    }
  }
  private func navigate(_ e: NSEvent) {
    guard !urls.isEmpty else { return }
    let current = keyboardItem.flatMap { selection.contains($0) ? $0 : nil } ?? firstChosen
    var target = urls[isListMode ? 0 : min(urls.count - 1, page * capacity)]
    if let current = current, let i = urls.firstIndex(of: current) {
      let forward = e.keyCode == 124 || e.keyCode == 125
      if isListMode {
        if e.keyCode == 124 {
          if expandable.contains(current), !expandedPaths.contains(current.path) {
            toggleBranch(current)
            return
          }
          guard i + 1 < urls.count, urls[i + 1].deletingLastPathComponent().path == current.path
          else { return }
          target = urls[i + 1]
        } else if e.keyCode == 123 {
          if expandedPaths.contains(current.path) {
            toggleBranch(current)
            return
          }
          guard
            let parent = urls.first(where: { $0.path == current.deletingLastPathComponent().path })
          else { return }
          target = parent
        } else {
          target = urls[max(0, min(urls.count - 1, i + (forward ? 1 : -1)))]
        }
      } else if let origin = rects[current] {
        let horizontal = e.keyCode == 123 || e.keyCode == 124
        var best = CGFloat.infinity
        target = current
        for (url, r) in rects {
          let dx = r.midX - origin.midX
          let dy = r.midY - origin.midY
          let along = (horizontal ? dx : dy) * (forward ? 1 : -1)
          guard along > 2 else { continue }
          let rank = along + abs(horizontal ? dy : dx) * 3
          if rank < best {
            target = url
            best = rank
          }
        }
        if target == current && horizontal {
          let next = page + (forward ? -1 : 1)
          if next >= 0 && next < pages { target = urls[next * capacity] }
        }
      }
    }
    if e.modifierFlags.contains(.shift), let first = anchor ?? current {
      selectRange(from: first, through: target)
    } else {
      anchor = target
      selection = [target]
    }
    keyboardItem = target
    showItem(target)
  }
  private func selectRange(from first: URL, through last: URL) {
    guard let start = urls.firstIndex(of: first), let end = urls.firstIndex(of: last) else {
      anchor = last
      selection = [last]
      return
    }
    anchor = first
    selection = Set(urls[min(start, end)...max(start, end)])
  }
  @objc private func selectCurrentPage() {
    if isListMode {
      selectAllResults()
    } else {
      selectResults(urls.dropFirst(page * capacity).prefix(capacity))
    }
  }
  @objc private func selectAllResults() {
    selectResults(urls[...])
  }
  private func selectResults(_ items: ArraySlice<URL>) {
    selection = Set(items)
    let current = keyboardItem.flatMap { selection.contains($0) ? $0 : nil } ?? items.first
    keyboardItem = current
    anchor = current
    needsDisplay = true
  }
  private let ops = FileOperations()
  private var folder: URL?
  private var rootFolder: URL?
  private var parents = [URL]()
  private var canvasHeight: CGFloat {
    max(1, bounds.height - (!isListMode && !parents.isEmpty ? 45 : 0))
  }
  private var panelHovered = false
  private var panelTracking: NSTrackingArea?
  private var navigationRect: NSRect {
    let area = isListMode ? listFrame : bounds
    var width = area.width - 18
    if isListMode { width = listSelectionStatusRect.minX - area.minX - 17 }
    return NSRect(x: area.minX + 9, y: area.maxY - 39, width: max(1, width), height: 29)
  }
  private var listSelectionStatusRect: NSRect {
    let area = listFrame
    let width = min(220, max(0, area.width - 24) * (parents.isEmpty ? 1 : 0.45))
    return NSRect(
      x: area.maxX - 12 - width, y: area.maxY - (parents.isEmpty ? 22 : 32),
      width: width, height: 16)
  }
  private var trackingFrame: NSRect {
    isListMode ? listFrame : navigationRect.insetBy(dx: -6, dy: -8)
  }
  private func updateHover(_ inside: Bool) {
    guard inside != panelHovered else { return }
    panelHovered = inside
    needsDisplay = true
  }
  private func refreshTracking() {
    let active = trackingFrame
    // Keep the same enter/exit pair while the borderless list window changes size.
    if panelTracking?.options.contains(.inVisibleRect) != isListMode
      || (!isListMode && panelTracking?.rect != active)
    {
      if let previous = panelTracking { removeTrackingArea(previous) }
      var options: NSTrackingArea.Options = [.activeAlways, .mouseEnteredAndExited, .enabledDuringMouseDrag]
      if isListMode { options.insert(.inVisibleRect) }
      let newArea = NSTrackingArea(
        rect: isListMode ? .zero : active, options: options, owner: self, userInfo: nil)
      panelTracking = newArea
      addTrackingArea(newArea)
    }
    guard let host = window else {
      updateHover(false)
      return
    }
    updateHover(active.contains(convert(host.mouseLocationOutsideOfEventStream, from: nil)))
  }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    refreshTracking()
  }
  var onListBoundary: ((Bool) -> Void)?
  override func mouseEntered(with event: NSEvent) {
    if event.trackingArea === panelTracking {
      let inside = trackingFrame.contains(convert(event.locationInWindow, from: nil))
      updateHover(inside)
      if isListMode && inside { onListBoundary?(true) }
    } else {
      super.mouseEntered(with: event)
    }
  }
  override func mouseExited(with event: NSEvent) {
    if event.trackingArea === panelTracking {
      updateHover(false)
      if isListMode { onListBoundary?(false) }
    } else {
      super.mouseExited(with: event)
    }
  }
  private typealias Crumb = (index: Int, title: String, rect: NSRect)
  private var crumbs: [Crumb] {
    guard let current = folder, !parents.isEmpty else { return [] }
    let area = navigationRect
    let names = (parents + [current]).enumerated().map {
      $0.offset == 0 ? ui("桌面", "Desktop") : $0.element.lastPathComponent
    }
    let limit = max(4, Int(area.width / 95))
    var indices = Array(names.indices)
    if indices.count > limit { indices = [0, -1] + Array(indices.suffix(limit - 2)) }
    let font = NSFont.systemFont(ofSize: 12, weight: .medium)
    let spacing: CGFloat = 17
    var available = max(1, area.width - 12 - spacing * CGFloat(indices.count - 1))
    var left = area.minX + 6
    var entries = [Crumb]()
    for (offset, id) in indices.enumerated() {
      let title = id < 0 ? "…" : names[id]
      let natural = ceil((title as NSString).size(withAttributes: [.font: font]).width) + 16
      let width = min(natural, available / CGFloat(indices.count - offset))
      entries.append((id, title, NSRect(x: left, y: area.minY, width: width, height: area.height)))
      available -= width
      left += width + spacing
    }
    return entries
  }
  private func visitAncestor(_ index: Int) {
    guard parents.indices.contains(index) else { return }
    let ancestor = parents[index]
    parents = Array(parents.prefix(index))
    visit(ancestor)
    focus()
  }
  @objc private func chooseAncestor(_ sender: NSMenuItem) { visitAncestor(sender.tag) }
  private func handleCrumb(_ point: NSPoint, event: NSEvent) -> Bool {
    guard let hit = crumbs.first(where: { $0.rect.contains(point) }) else { return false }
    if hit.index < 0 {
      let menu = NSMenu()
      for i in parents.indices.reversed() where i > 0 && !crumbs.contains(where: { $0.index == i })
      {
        let action = menu.addItem(
          withTitle: parents[i].lastPathComponent, action: #selector(chooseAncestor(_:)),
          keyEquivalent: "")
        action.target = self
        action.tag = i
        action.image = menuSymbol("folder")
      }
      showContextMenu(menu, event: event)
    } else {
      visitAncestor(hit.index)
    }
    return true
  }
  private func openWithSystem(_ url: URL) {
    if !isListMode, (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
      !NSWorkspace.shared.isFilePackage(atPath: url.path)
    {
      let finder = URL(
        fileURLWithPath: "/System/Library/CoreServices/Finder.app", isDirectory: true)
      NSWorkspace.shared.open(
        [url], withApplicationAt: finder, configuration: NSWorkspace.OpenConfiguration()
      ) { [weak self] _, error in
        if error != nil { DispatchQueue.main.async { self?.showFileMessage(ui("无法在访达中打开文件夹", "Could not open the folder in Finder")) } }
      }
    } else {
      NSWorkspace.shared.open(url)
    }
  }
  private func openItem(_ url: URL) {
    guard isListMode else {
      openWithSystem(url)
      return
    }
    guard let current = folder, let child = directory(url) else {
      NSWorkspace.shared.open(url)
      return
    }
    var intermediates = [URL]()
    var cursor = child.deletingLastPathComponent()
    while cursor.path != current.path {
      guard cursor.path != "/", intermediates.count < 32 else { return }
      intermediates.append(cursor)
      cursor = cursor.deletingLastPathComponent()
    }
    parents.append(current)
    parents.append(contentsOf: intermediates.reversed())
    visit(child)
    focus()
  }
  @objc private func upDirectory() {
    guard let parent = parents.popLast() else { return }
    visit(parent)
    focus()
  }
  @objc private func backToRoot() {
    guard let root = rootFolder else { return }
    parents.removeAll()
    visit(root)
    focus()
  }
  private func drawNavigation(_ attrs: [NSAttributedString.Key: Any]) {
    let items = crumbs
    guard let last = items.last else { return }
    var area = navigationRect
    area.size.width = last.rect.maxX + 6 - area.minX
    surfacePaper.withAlphaComponent(lightSurface ? 0.78 : 0.38).setFill()
    NSBezierPath(roundedRect: area, xRadius: 8, yRadius: 8).fill()
    for entry in items {
      var style = attrs
      if entry.index == parents.count {
        style[.font] = NSFont.systemFont(ofSize: 12, weight: .semibold)
      }
      if entry.index != 0 {
        ("›" as NSString).draw(
          in: NSRect(x: entry.rect.minX - 17, y: entry.rect.minY + 6, width: 17, height: 18),
          withAttributes: attrs)
      }
      (entry.title as NSString).draw(in: entry.rect.insetBy(dx: 3, dy: 6), withAttributes: style)
    }
  }
  private func drawListSelectionStatus(_ attrs: [NSAttributedString.Key: Any]) {
    guard isListMode, panelHovered, !selection.isEmpty else { return }
    let frame = listSelectionStatusRect
    guard needsToDraw(frame) else { return }
    let style = NSMutableParagraphStyle()
    style.alignment = .right
    style.lineBreakMode = .byTruncatingTail
    var label = attrs
    label[.font] = NSFont.systemFont(ofSize: 11, weight: .medium)
    label[.foregroundColor] = surfaceInk.withAlphaComponent(0.72)
    label[.paragraphStyle] = style
    let selected = selection.count.formatted(.number)
    let total = urls.count.formatted(.number)
    (ui("选择了 \(selected) 项（共 \(total) 项）", "\(selected) of \(total) selected") as NSString)
      .draw(in: frame, withAttributes: label)
  }
  private var urls = [URL]()
  private var searchField: NSSearchField?
  private var searchQuery = ""
  private var unfilteredURLs = [URL]()
  private var originalScrollY: CGFloat = 0
  private var originalPage = 0
  private var iconSearchHeight: CGFloat { !isListMode && searchField != nil ? 44 : 0 }

  @objc func beginSearch() {
    cancelPendingRename()
    if searchField == nil {
      let field = NSSearchField()
      field.placeholderString = searchPrompt
      field.delegate = self
      field.sendsSearchStringImmediately = true
      field.target = self
      field.action = #selector(filterChanged)
      originalScrollY = scrollY
      originalPage = page
      unfilteredURLs = urls
      searchField = field
      addSubview(field)
      if !isListMode, let target = firstChosen { showItem(target) } else { arrange() }
    }
    window?.makeKey()
    searchField?.selectText(nil)
  }

  private func endSearch() {
    guard let field = searchField else { return }
    searchField = nil
    searchQuery = ""
    field.delegate = nil
    field.target = nil
    window?.makeFirstResponder(self)
    field.removeFromSuperview()
    urls = unfilteredURLs
    unfilteredURLs = []
    scrollY = originalScrollY
    page = originalPage
    if let target = firstChosen { showItem(target) } else { arrange() }
  }

  private func filteredURLs(_ query: String) -> [URL] {
    query.isEmpty ? unfilteredURLs : unfilteredURLs.filter {
      $0.lastPathComponent.localizedStandardContains(query)
    }
  }

  @objc private func filterChanged() {
    guard let field = searchField,
      (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
    guard field.stringValue != searchQuery else { return }
    searchQuery = field.stringValue
    cancelPendingRename()
    urls = filteredURLs(searchQuery)
    if !selection.isEmpty { selection.formIntersection(urls) }
    keyboardItem = firstChosen
    anchor = keyboardItem
    scrollY = searchQuery.isEmpty ? originalScrollY : 0
    page = searchQuery.isEmpty ? originalPage : 0
    if !isListMode, let target = keyboardItem { showItem(target) } else { arrange() }
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
    guard control === searchField, !textView.hasMarkedText() else { return false }
    switch command {
    case #selector(NSResponder.cancelOperation(_:)):
      endSearch()
    case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)),
      #selector(NSResponder.insertNewline(_:)):
      filterChanged()
      guard let item = command == #selector(NSResponder.moveUp(_:)) ? urls.last : urls.first
      else { return true }
      window?.makeFirstResponder(self)
      selection = [item]
      keyboardItem = item
      anchor = item
      showItem(item)
    default: return false
    }
    return true
  }
  private var rects = [URL: NSRect]()
  private let fileIcons: NSCache<NSURL, NSImage> = {
    let cache = NSCache<NSURL, NSImage>()
    cache.countLimit = 384
    return cache
  }()
  private func fileIcon(_ url: URL) -> NSImage {
    if let image = fileIcons.object(forKey: url as NSURL) { return image }
    let image = NSWorkspace.shared.icon(forFile: url.path)
    fileIcons.setObject(image, forKey: url as NSURL)
    return image
  }
  private var rowLabels = [URL: [String]]()
  private func fields(for u: URL) -> [String] {
    if let cached = rowLabels[u] { return cached }
    let value = info[u]
    let bytes =
      value?.isDirectory == true
      ? "—"
      : value?.fileSize.map {
        ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file)
      } ?? "—"
    let labels = [
      u.lastPathComponent,
      value?.contentModificationDate.map { dateFormat.string(from: $0) } ?? "—", bytes,
      value?.localizedTypeDescription ?? "—",
      value?.addedToDirectoryDate.map { dateFormat.string(from: $0) } ?? "—",
    ]
    if rowLabels.count >= 1024 { rowLabels.removeAll(keepingCapacity: true) }
    rowLabels[u] = labels
    return labels
  }
  private func visibleRows(in body: NSRect) -> Range<Int> {
    let first = min(urls.count, max(0, Int(scrollY / rowHeight)))
    return first..<min(urls.count, first + Int(body.height / rowHeight) + 2)
  }
  private var selection = Set<URL>() {
    didSet {
      if isListMode && oldValue.count != selection.count {
        setNeedsDisplay(listSelectionStatusRect)
      }
    }
  }
  private var positions = [String: [Double]]()
  private var watch: DispatchSourceFileSystemObject?
  private var start = NSPoint.zero
  private var pressed: URL?
  private var original = Set<URL>()
  private var rubber: NSRect?
  private var clearListSelectionOnClick = false
  private var page = 0
  private(set) var isListMode = UserDefaults.standard.bool(forKey: "CanvasListMode")
  var onViewModeChange: (() -> Void)?
  private var sortIndex = min(4, max(0, UserDefaults.standard.integer(forKey: "CanvasSortColumn")))
  private var descending = UserDefaults.standard.bool(forKey: "CanvasSortDescending")
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
    scroller.needsDisplay = true
  }
  func refreshLanguage() {
    titles = Self.localizedColumnTitles
    scroller.setAccessibilityLabel(ui("列表滚动条", "List scroll bar"))
    latestFinderCut = ui("等待访达 ⌃X 或 ⌘X", "Waiting for ⌃X or ⌘X in Finder")
    searchField?.placeholderString = searchPrompt
    inboxBadge?.setAccessibilityLabel(ui("待整理", "Inbox"))
    arrange()
  }
  private var searchPrompt: String {
    isListMode ? ui("搜索当前目录和已展开的项目", "Search folder and expanded items")
      : ui("按文件名搜索所有页面", "Search all pages by name")
  }
  private var titles = DesktopView.localizedColumnTitles
  private static var localizedColumnTitles: [String] {
    [ui("名称", "Name"), ui("修改日期", "Modified"), ui("大小", "Size"), ui("种类", "Kind"), ui("添加日期", "Added")]
  }
  private let rowHeight: CGFloat = 26
  private var headerBottom: CGFloat { listFrame.minY + 35 }
  private var listTop: CGFloat { headerBottom + (searchField == nil ? 0 : 33) }
  private var scrollY: CGFloat = 0
  private var anchor: URL?
  private var info = [URL: URLResourceValues]()
  private let dateFormat: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "yyyy/MM/dd HH:mm"
    return f
  }()
  private static let panelBackupKey = "DeskFolderLastValidPanel"
  private static func validPanel(_ v: [Double]) -> Bool {
    guard (3...4).contains(v.count), v.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1 }),
      v[1] > 0, v[2] > 0 else { return false }
    return v[0] + v[1] <= 1.000001 && (v.count == 3 || v[3] + v[2] <= 1.000001)
  }
  private var panelValues: [Double] = {
    for key in [DesktopView.panelBackupKey, "CanvasPanelRatios"] {
      if let v = UserDefaults.standard.array(forKey: key) as? [Double], DesktopView.validPanel(v) {
        return v
      }
    }
    return [0, 1, 1]
  }()
  var workspaceSize: NSSize = .zero {
    didSet {
      guard workspaceSize != oldValue else { return }
      finishColumnResize()
      if panelGesture != nil { cancelPanelGesture() } else { arrange() }
    }
  }
  var interactiveListFrame: NSRect {
    panelGesture?.preview ?? Self.restoredPanel(panelValues, within: listWorkspace)
  }
  static func windowRect(for list: NSRect, in workspace: NSRect) -> NSRect {
    NSRect(
      x: workspace.minX + list.minX, y: workspace.maxY - list.maxY, width: list.width,
      height: list.height)
  }
  var onInteractionFrameChange: (() -> Void)? {
    didSet {
      lastInteractionFrame = nil
      notifyInteractionFrame()
    }
  }
  private var lastInteractionFrame: (mode: Bool, frame: NSRect, bounds: NSRect)?
  private func notifyInteractionFrame() {
    guard let notify = onInteractionFrameChange else { return }
    let area = isListMode ? interactiveListFrame : bounds
    if let last = lastInteractionFrame, last.mode == isListMode, last.frame == area,
      last.bounds == bounds
    {
      return
    }
    lastInteractionFrame = (isListMode, area, bounds)
    notify()
  }
  private var listFrame: NSRect {
    NSRect(origin: .zero, size: interactiveListFrame.size)
  }
  static func restoredPanel(_ values: [Double], within area: NSRect) -> NSRect {
    let v = validPanel(values) ? values : [0, 1, 1]
    let width = min(area.width, max(520, (area.width * CGFloat(v[1])).rounded()))
    let height = min(area.height, max(144, (area.height * CGFloat(v[2])).rounded()))
    let x = min(area.width - width, max(0, (area.width * CGFloat(v[0])).rounded()))
    let y = min(
      area.height - height, max(0, (area.height * CGFloat(v.count > 3 ? v[3] : 0)).rounded()))
    return NSRect(x: area.minX + x, y: area.minY + y, width: width, height: height)
  }
  static func panelRatios(_ frame: NSRect, within area: NSRect) -> [Double] {
    [
      Double((frame.minX - area.minX) / area.width), Double(frame.width / area.width),
      Double(frame.height / area.height), Double((frame.minY - area.minY) / area.height),
    ]
  }
  private let listScrollBarWidth = ListScroller.scrollerWidth(for: .small, scrollerStyle: .legacy)
  private let resizeInset: CGFloat = 7
  private let resizeCorner: CGFloat = 15
  private var listBodyHeight: CGFloat {
    max(1, listFrame.maxY - listTop - (parents.isEmpty ? 27 : 42))
  }
  private var listContent: NSRect {
    let frame = listFrame
    return NSRect(
      x: frame.minX + 5, y: listTop,
      width: max(1, frame.width - 10), height: listBodyHeight)
  }
  // A panel drag is a transaction. Only a matching release may publish its preview.
  private struct PanelGesture {
    let original: NSRect
    let area: NSRect
    let screen: NSRect
    let origin: NSPoint
    let edge: PanelEdge?
    var timestamp: TimeInterval
    var preview: NSRect?

    mutating func update(_ point: NSPoint, at time: TimeInterval, releasePointer: NSPoint?) -> Bool {
      guard time.isFinite, time >= timestamp, point.x.isFinite, point.y.isFinite else { return false }
      // The cursor confirms the release independently, even if a bad drag sample repeats.
      // Never limit the distance from the start or the last sample of a fast drag.
      if let live = releasePointer {
        guard hypot(point.x - live.x, point.y - live.y) <= 96 else { return false }
      }
      timestamp = time
      let delta = NSPoint(x: point.x - origin.x, y: point.y - origin.y)
      if let edge {
        preview = DesktopView.resizedPanel(from: original, within: area, delta: delta,
          side: edge.side, top: edge.vertical < 0, bottom: edge.vertical > 0)
      } else if hypot(delta.x, delta.y) > 2 || preview != nil {
        let x = min(area.maxX - original.width, max(area.minX, (original.minX + delta.x).rounded()))
        let y = min(area.maxY - original.height, max(area.minY, (original.minY + delta.y).rounded()))
        preview = NSRect(origin: NSPoint(x: x, y: y), size: original.size)
      }
      return true
    }
  }

  private var panelGesture: PanelGesture?

  private func beginPanelGesture(_ event: NSEvent, edge: PanelEdge?) {
    guard let screen = NSScreen.screens.first, let window, event.window === window,
      let point = event.cgEvent?.location, point.x.isFinite, point.y.isFinite,
      screen.visibleFrame.size == workspaceSize else { return }
    let local = window.convertPoint(toScreen: event.locationInWindow)
    guard hypot(point.x - local.x, point.y - (screen.frame.maxY - local.y)) <= 4 else { return }
    panelGesture = PanelGesture(original: interactiveListFrame, area: listWorkspace,
      screen: screen.visibleFrame, origin: point, edge: edge,
      timestamp: event.timestamp)
    beginLayoutCursor(edge?.cursor ?? .closedHand)
    needsDisplay = true
  }

  private func trackPanel(_ event: NSEvent) {
    guard var gesture = panelGesture else { return }
    let releasing = event.type == .leftMouseUp
    guard let screen = NSScreen.screens.first, let window, event.window === window,
      window.isVisible, gesture.screen == screen.visibleFrame, gesture.area == listWorkspace,
      let point = event.cgEvent?.location else { cancelPanelGesture(); return }
    var pointer: NSPoint?
    if releasing {
      guard gesture.preview != nil else { cancelPanelGesture(); return }
      let live = NSEvent.mouseLocation
      pointer = NSPoint(x: live.x, y: screen.frame.maxY - live.y)
    }
    guard gesture.update(point, at: event.timestamp, releasePointer: pointer)
    else { cancelPanelGesture(); return }
    if releasing {
      if let frame = gesture.preview, frame != gesture.original {
        let values = Self.panelRatios(frame, within: gesture.area)
        if Self.validPanel(values) {
          panelValues = values
          saveLayout()
        }
      }
      cancelPanelGesture()
    } else {
      panelGesture = gesture
      arrange()
    }
  }

  func cancelPanelGesture() {
    guard panelGesture != nil else { return }
    panelGesture = nil
    lastInteractionFrame = nil
    endLayoutCursor()
    arrange()
  }
  private var headerClick = false
  private lazy var scroller: NSScroller = {
    let bar = ListScroller(frame: NSRect(x: 0, y: 0, width: listScrollBarWidth, height: 160))
    bar.scrollerStyle = .legacy
    bar.controlSize = .small
    bar.isEnabled = true
    bar.isContinuous = true
    bar.setAccessibilityLabel(ui("列表滚动条", "List scroll bar"))
    bar.target = self
    bar.action = #selector(scrollList(_:))
    bar.isHidden = true
    return bar
  }()
  @objc private func scrollList(_ bar: NSScroller) {
    cancelPendingRename()
    switch bar.hitPart {
    case .decrementPage: scrollY -= listContent.height
    case .incrementPage: scrollY += listContent.height
    case .decrementLine: scrollY -= rowHeight
    case .incrementLine: scrollY += rowHeight
    default: scrollY = CGFloat(bar.doubleValue) * scrollLimit
    }
    arrange()
  }
  private var order: [Int] = {
    let a = UserDefaults.standard.array(forKey: "CanvasColumnOrder") as? [Int] ?? []
    return a.sorted() == Array(0..<5) ? a : Array(0..<5)
  }()
  private var hiddenColumns: Set<Int> = {
    let ids = Set(UserDefaults.standard.array(forKey: "CanvasHiddenColumns") as? [Int] ?? [])
      .intersection(0..<5)
    return ids.count < 5 ? ids : []
  }()
  private var visibleColumns: [Int] { order.filter { !hiddenColumns.contains($0) } }
  private var headerSource: Int?
  private var headerDestination: Int?
  private static let initialWeights: [CGFloat] = [39, 18, 11, 14, 18]
  private var columnWeights: [CGFloat] = {
    guard let list = UserDefaults.standard.array(forKey: "CanvasColumnWeights") as? [Double],
      list.count == 5, list.allSatisfy({ $0.isFinite && $0 > 0 && $0 <= 101 })
    else { return DesktopView.initialWeights }
    return list.map { CGFloat($0) }
  }()
  private let minimumWidths: [CGFloat] = [105, 86, 57, 66, 86]
  private var resizingColumn:
    (slot: Int, left: Int, right: Int, startLeft: CGFloat, sum: CGFloat, scale: CGFloat)?
  private var columns: [CGFloat] {
    let c = listContent
    let visible = visibleColumns
    let total = visible.reduce(CGFloat(0)) { $0 + columnWeights[$1] }
    let minimum = visible.reduce(CGFloat(0)) { $0 + minimumWidths[$1] }
    let width = max(1, c.width - 8)
    let factor = min(1, width / minimum)
    let extra = max(0, width - minimum)
    var result = [c.minX + 4]
    for k in visible {
      let cellWidth = minimumWidths[k] * factor + extra * columnWeights[k] / total
      result.append((result.last ?? 0) + cellWidth)
    }
    return result
  }
  private func beginColumnResize(at point: NSPoint) -> Bool {
    let visible = visibleColumns
    let xs = columns
    guard visible.count > 1,
      let slot = (1..<visible.count).first(where: { abs(xs[$0] - point.x) <= 5 })
    else { return false }
    let left = visible[slot - 1]
    let right = visible[slot]
    let extra = listContent.width - 8 - visible.reduce(CGFloat(0)) { $0 + minimumWidths[$1] }
    guard extra > 0 else { return false }
    let factor = visible.reduce(CGFloat(0)) { $0 + columnWeights[$1] } / extra
    resizingColumn = (
      slot, left, right, columnWeights[left], columnWeights[left] + columnWeights[right], factor
    )
    headerSource = nil
    headerDestination = nil
    pressed = nil
    rubber = nil
    beginLayoutCursor(.resizeLeftRight)
    needsDisplay = true
    return true
  }
  private func finishColumnResize() {
    guard resizingColumn != nil else { return }
    resizingColumn = nil
    saveColumns()
    endLayoutCursor()
  }
  private func headerSlot(_ x: CGFloat) -> Int {
    let xs = columns
    return xs.indices.dropLast().first(where: { x < xs[$0 + 1] }) ?? max(0, xs.count - 2)
  }
  private func columnsMenu() -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false
    for id in order {
      let entry = menu.addItem(
        withTitle: titles[id], action: #selector(changeColumn(_:)), keyEquivalent: "")
      entry.target = self
      entry.tag = id
      entry.image = columnIcon(id)
      entry.state = hiddenColumns.contains(id) ? .off : .on
      entry.isEnabled = entry.state == .off || visibleColumns.count > 1
    }
    menu.addItem(.separator())
    let reset = menu.addItem(
      withTitle: ui("恢复默认列", "Reset Columns"), action: #selector(defaultColumns), keyEquivalent: "")
    reset.target = self
    reset.image = menuSymbol("arrow.counterclockwise")
    return menu
  }
  @objc private func defaultColumns() {
    order = Array(titles.indices)
    hiddenColumns = []
    columnWeights = Self.initialWeights
    saveColumns()
  }
  @objc private func changeColumn(_ item: NSMenuItem) {
    if hiddenColumns.contains(item.tag) {
      hiddenColumns.remove(item.tag)
    } else if visibleColumns.count > 1 {
      hiddenColumns.insert(item.tag)
    }
    saveColumns()
  }
  private func saveColumns() {
    saveLayout()
    arrange()
    window?.invalidateCursorRects(for: self)
  }
  private struct PanelEdge {
    let rect: NSRect
    let side: Int
    let vertical: Int
    var cursor: NSCursor {
      if side == 0 { return .resizeUpDown }
      if vertical == 0 { return .resizeLeftRight }
      if #available(macOS 15.0, *) {
        let position: NSCursor.FrameResizePosition =
          vertical < 0 ? (side < 0 ? .topLeft : .topRight) : (side < 0 ? .bottomLeft : .bottomRight)
        return .frameResize(position: position, directions: .all)
      }
      return .crosshair
    }
  }
  private var edges: [PanelEdge] {
    let f = listFrame
    let corner = resizeCorner
    let edge = resizeInset
    var values = [PanelEdge]()
    for x in [-1, 1] {
      for y in [-1, 1] {
        values.append(
          PanelEdge(
            rect: NSRect(
              x: x < 0 ? f.minX : f.maxX - corner, y: y < 0 ? f.minY : f.maxY - corner,
              width: corner, height: corner), side: x, vertical: y))
      }
      values.append(
        PanelEdge(
          rect: NSRect(
            x: x < 0 ? f.minX : f.maxX - edge, y: f.minY + corner, width: edge,
            height: f.height - 2 * corner), side: x, vertical: 0))
      values.append(
        PanelEdge(
          rect: NSRect(
            x: f.minX + corner, y: x < 0 ? f.minY : f.maxY - edge, width: f.width - 2 * corner,
            height: edge), side: 0, vertical: x))
    }
    return values
  }
  override var mouseDownCanMoveWindow: Bool { false }
  override func hitTest(_ point: NSPoint) -> NSView? {
    if isListMode, !isHidden, let parent = superview {
      let local = convert(point, from: parent)
      if edges.contains(where: { $0.rect.contains(local) }) { return self }
    }
    return super.hitTest(point)
  }
  // A live frame change rebuilds cursor rects before the mouse leaves the old edge.
  // Hold just this view's cursor for the gesture; leave subview cursor rects intact.
  private var layoutCursor: NSCursor?
  private func beginLayoutCursor(_ cursor: NSCursor) {
    layoutCursor = cursor
    discardCursorRects()
    cursor.set()
    NotificationCenter.default.addObserver(
      self, selector: #selector(interruptLayoutGesture(_:)),
      name: NSWindow.didResignKeyNotification, object: window)
  }
  @objc private func interruptLayoutGesture(_ note: Notification) {
    finishColumnResize()
    cancelPanelGesture()
  }
  private func endLayoutCursor() {
    guard let cursor = layoutCursor else { return }
    NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
    layoutCursor = nil
    if NSCursor.current == cursor { NSCursor.arrow.set() }
    window?.invalidateCursorRects(for: self)
  }
  override func resetCursorRects() {
    super.resetCursorRects()
    guard layoutCursor == nil else { return }
    for entry in crumbs where entry.index != parents.count {
      addCursorRect(entry.rect, cursor: .pointingHand)
    }
    guard isListMode else { return }
    let f = listFrame
    for x in columns.dropFirst().dropLast() {
      addCursorRect(
        NSRect(x: x - 5, y: f.minY + 7, width: 10, height: 28), cursor: .resizeLeftRight)
    }
    for edge in edges { addCursorRect(edge.rect, cursor: edge.cursor) }
  }
  static func resizedPanel(
    from original: NSRect, within workspace: NSRect, delta: NSPoint,
    side: Int, top: Bool, bottom: Bool
  ) -> NSRect {
    let minimumWidth = min(workspace.width, 520)
    let minimumHeight = min(workspace.height, 144)
    var left = original.minX
    var right = original.maxX
    var upper = original.minY
    var lower = original.maxY
    if side < 0 { left = max(workspace.minX, min(right - minimumWidth, left + delta.x)) }
    if side > 0 { right = min(workspace.maxX, max(left + minimumWidth, right + delta.x)) }
    if top { upper = max(workspace.minY, min(lower - minimumHeight, upper + delta.y)) }
    if bottom { lower = min(workspace.maxY, max(upper + minimumHeight, lower + delta.y)) }
    return NSRect(
      x: left.rounded(), y: upper.rounded(),
      width: right.rounded() - left.rounded(), height: lower.rounded() - upper.rounded())
  }

  private var listWorkspace: NSRect {
    NSRect(
      x: 12, y: 10, width: max(1, floor(workspaceSize.width - 24)),
      height: max(1, floor(workspaceSize.height - 20)))
  }

  @objc func toggleListMode() {
    endSearch()
    cancelPendingRename()
    endRename(false)
    finishColumnResize()
    cancelPanelGesture()
    isListMode.toggle()
    onViewModeChange?()
    if !isListMode, !parents.isEmpty, let root = rootFolder {
      parents = []
      visit(root)
    }
    window?.invalidateCursorRects(for: self)
    saveLayout()
    page = 0
    scrollY = 0
    selection = []
    anchor = nil
    reload()
    notifyInteractionFrame()
  }
  @objc private func chooseSort(_ item: NSMenuItem) { sortBy(item.tag) }
  private func sortBy(_ index: Int) {
    descending = index == sortIndex ? !descending : (index == 1 || index == 4)
    sortIndex = index
    saveLayout()
    if !isListMode, searchField == nil {
      positions.removeAll()
      UserDefaults.standard.removeObject(forKey: key)
    }
    page = 0
    scrollY = 0
    reload()
  }
  private func sortEntries(_ items: [URL]) -> [URL] {
    let index = sortIndex
    let order: ComparisonResult = descending ? .orderedDescending : .orderedAscending
    let entries = items.map { url in
      (url: url, name: url.lastPathComponent, values: index == 0 ? nil : info[url])
    }
    return entries.sorted { a, b in
      var comparison: ComparisonResult = .orderedSame
      switch index {
      case 1:
        comparison = (a.values?.contentModificationDate ?? .distantPast).compare(
          b.values?.contentModificationDate ?? .distantPast)
      case 2:
        let left = a.values?.fileSize ?? -1
        let right = b.values?.fileSize ?? -1
        if left != right { comparison = left < right ? .orderedAscending : .orderedDescending }
      case 3:
        comparison = (a.values?.localizedTypeDescription ?? "").localizedStandardCompare(
          b.values?.localizedTypeDescription ?? "")
      case 4:
        comparison = (a.values?.addedToDirectoryDate ?? .distantPast).compare(
          b.values?.addedToDirectoryDate ?? .distantPast)
      default: break
      }
      if comparison == .orderedSame {
        comparison = a.name.localizedStandardCompare(b.name)
      }
      return comparison == order
    }.map(\.url)
  }
  private var scrollLimit: CGFloat { max(0, CGFloat(urls.count) * rowHeight - listBodyHeight) }
  override func scrollWheel(with e: NSEvent) {
    cancelPendingRename()
    guard isListMode, listFrame.contains(convert(e.locationInWindow, from: nil)) else {
      super.scrollWheel(with: e)
      return
    }
    scrollY -= e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 1 : rowHeight)
    arrange()
  }
  private(set) var hasOpaqueListBackground = UserDefaults.standard.bool(
    forKey: "DeskFolderOpaqueListBackground")

  @objc func toggleListBackground() {
    hasOpaqueListBackground.toggle()
    saveLayout()
    needsDisplay = true
  }

  private func addListBackgroundItem(to menu: NSMenu) {
    let item = menu.addItem(
      withTitle: ui("不透明背景", "Opaque Background"), action: #selector(toggleListBackground), keyEquivalent: "")
    item.target = self
    item.image = menuSymbol("circle.lefthalf.filled")
    item.state = hasOpaqueListBackground ? .on : .off
  }

  private func drawList(_ attrs: [NSAttributedString.Key: Any], lightSurface: Bool,
    surfaceInk: NSColor, surfacePaper: NSColor) {
    let xs = columns
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byTruncatingMiddle
    var label = attrs
    label[.paragraphStyle] = paragraph
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    let panel = listFrame
    let body = listContent
    let perimeter = NSBezierPath(
      roundedRect: panel.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
    if hasOpaqueListBackground {
      let background = lightSurface ? NSColor(white: 0.91, alpha: 1)
        : NSColor(srgbRed: 43.0 / 255, green: 44.0 / 255, blue: 40.0 / 255, alpha: 1)
      background.setFill()
      perimeter.fill()
    }
    perimeter.addClip()
    if panelHovered || panelGesture?.edge != nil {
      surfaceInk.withAlphaComponent(0.28).setStroke()
      perimeter.stroke()
    }
    let header = NSRect(x: panel.minX, y: panel.minY, width: panel.width, height: 32)
    surfacePaper.withAlphaComponent(lightSurface ? 0.75 : 0.36).setFill()
    NSBezierPath(roundedRect: header, xRadius: 8, yRadius: 8).fill()
    let visible = visibleColumns
    for (i, id) in visible.enumerated() {
      if let to = headerDestination, let from = headerSource {
        if i == from {
          surfaceInk.withAlphaComponent(0.17).setFill()
          NSRect(x: xs[i], y: header.minY, width: xs[i + 1] - xs[i], height: header.height).fill()
        }
        if i == to {
          NSColor.controlAccentColor.setFill()
          NSRect(
            x: xs[i > from ? i + 1 : i] - 1.5, y: header.minY + 2, width: 3,
            height: header.height - 4
          ).fill()
        }
      }
      label[.font] = NSFont.systemFont(ofSize: 12, weight: id == sortIndex ? .bold : .medium)
      let name = titles[id] + (id == sortIndex ? (descending ? "  ↓" : "  ↑") : "")
      let end = xs[i + 1]
      (name as NSString).draw(
        in: NSRect(x: xs[i] + 6, y: header.minY + 8, width: max(0, end - xs[i] - 10), height: 18),
        withAttributes: label)
      if i > 0 {
        surfaceInk.withAlphaComponent(0.2).setFill()
        NSRect(x: xs[i], y: header.minY + 8, width: 1, height: 16).fill()
      }
    }
    if let drag = resizingColumn, drag.slot < xs.count {
      NSColor.controlAccentColor.setFill()
      NSRect(x: xs[drag.slot] - 1, y: panel.minY + 4, width: 2, height: panel.height - 11).fill()
    }
    NSBezierPath(rect: body).addClip()
    if !searchQuery.isEmpty, urls.isEmpty, !failed {
      (ui("没有匹配的项目", "No matching items") as NSString).draw(at: NSPoint(x: body.minX + 12, y: body.minY + 6), withAttributes: attrs)
    }
    let iconSlot = visible.firstIndex(of: 0) ?? 0
    let fieldStyles = visible.map { column in
      var style = label
      style[.font] = NSFont.systemFont(
        ofSize: column == 0 ? 13 : 12, weight: column == 0 ? .medium : .regular)
      style[.foregroundColor] = surfaceInk.withAlphaComponent(column == 0 ? 1 : 0.88)
      return style
    }
    let evenAlpha: CGFloat = lightSurface ? (hasOpaqueListBackground ? 0.18 : 0.50) : 0.15
    let oddAlpha: CGFloat = lightSurface ? (hasOpaqueListBackground ? 0.72 : 0.62) : 0.24
    let evenFill = surfacePaper.withAlphaComponent(evenAlpha)
    let oddFill = surfacePaper.withAlphaComponent(oddAlpha)
    for i in visibleRows(in: body) {
      let u = urls[i]
      guard let r = rects[u], needsToDraw(r) else { continue }
      let iconX =
        xs[iconSlot] + 21
        + min(CGFloat(depths[u] ?? 0) * 16, max(0, xs[iconSlot + 1] - xs[iconSlot] - 86))
      let target = targetFolder == u
      let bg = NSBezierPath(roundedRect: r.insetBy(dx: 0, dy: 0.5), xRadius: 5, yRadius: 5)
      (i.isMultiple(of: 2) ? evenFill : oddFill).setFill()
      bg.fill()
      if target || selection.contains(u) {
        (target
          ? NSColor.controlAccentColor.withAlphaComponent(0.7)
          : surfaceInk.withAlphaComponent(0.24)).setFill()
        bg.fill()
        surfaceInk.withAlphaComponent(target ? 0.95 : 0.46).setStroke()
        bg.stroke()
      }
      if expandable.contains(u) {
        let arrow = NSRect(x: iconX - 19, y: r.minY + 2, width: 18, height: rowHeight - 4)
        let line = NSBezierPath()
        line.move(to: NSPoint(x: -2.5, y: -4))
        line.line(to: NSPoint(x: 1.5, y: 0))
        line.line(to: NSPoint(x: -2.5, y: 4))
        var transform = AffineTransform(translationByX: arrow.midX, byY: arrow.midY)
        if expandedPaths.contains(u.path) { transform.rotate(byDegrees: 90) }
        line.transform(using: transform)
        line.lineWidth = 1.7
        line.lineCapStyle = .round
        line.lineJoinStyle = .round
        surfaceInk.withAlphaComponent(0.9).setStroke()
        line.stroke()
      }
      fileIcon(u).draw(
        in: NSRect(x: iconX, y: r.minY + 3, width: 20, height: 20), from: .zero,
        operation: .sourceOver, fraction: cutSet.contains(u) ? 0.4 : 1, respectFlipped: true,
        hints: nil)
      let fields = fields(for: u)
      for (slot, j) in visible.enumerated() {
        let hasIcon = slot == iconSlot
        if hasIcon && u == editingURL { continue }
        let x = hasIcon ? iconX + 24 : xs[slot] + 8
        (fields[j] as NSString).draw(
          in: NSRect(x: x, y: r.minY + 5, width: max(0, xs[slot + 1] - x - 8), height: 18),
          withAttributes: fieldStyles[slot])
      }
    }
  }
  private var targetFolder: URL?
  private var pendingActions = [(id: UUID, label: String)]()
  func showFileMessage(_ text: String) {
    let id = UUID()
    pendingActions.append((id, text))
    needsDisplay = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 7) { [weak self] in
      self?.pendingActions.removeAll { $0.id == id }
      self?.needsDisplay = true
    }
  }
  private func feedback(_ action: String, count: Int) -> () -> Void {
    let id = UUID()
    pendingActions.append((id, ui("正在\(action) \(count) 项…", "\(action) · \(count)…")))
    needsDisplay = true
    displayIfNeeded()
    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
      guard let self = self, let i = self.pendingActions.firstIndex(where: { $0.id == id }) else {
        return
      }
      self.pendingActions[i].label = action + ui("仍在进行，请稍候…", " is still in progress…")
      self.needsDisplay = true
    }
    return { [weak self] in
      DispatchQueue.main.async {
        self?.pendingActions.removeAll { $0.id == id }
        self?.reload()
      }
    }
  }
  private func eligibleFolder(at point: NSPoint, excludeSelection: Bool = true) -> URL? {
    guard let candidate = item(point), !excludeSelection || !selection.contains(candidate) else {
      return nil
    }
    return directory(candidate)
  }
  private var expandedPaths = Set<String>()
  private var expandable = Set<URL>()
  private var depths = [URL: Int]()
  private var branchWatches = [String: DispatchSourceFileSystemObject]()
  private let maxDepth = 24
  private func treeIconX(_ rect: NSRect) -> CGFloat {
    let xs = columns
    let slot = visibleColumns.firstIndex(of: 0) ?? 0
    let i = Int(((rect.minY - listTop + scrollY) / rowHeight).rounded())
    let depth = urls.indices.contains(i) ? depths[urls[i]] ?? 0 : 0
    return xs[slot] + 21 + min(CGFloat(depth) * 16, max(0, xs[slot + 1] - xs[slot] - 86))
  }
  private func disclosureRect(_ rect: NSRect) -> NSRect {
    NSRect(x: treeIconX(rect) - 19, y: rect.minY + 2, width: 18, height: rowHeight - 4)
  }
  private func toggleBranch(_ url: URL) {
    guard expandable.contains(url), directory(url) != nil else { return }
    if !expandedPaths.insert(url.path).inserted { expandedPaths.remove(url.path) }
    reload()
  }
  private func directory(_ candidate: URL) -> URL? {
    guard let base = folder, candidate.path.hasPrefix(base.path + "/") else { return nil }
    var current = candidate
    for _ in 0...maxDepth {
      var item = stat()
      guard lstat(current.path, &item) == 0, (item.st_mode & S_IFMT) == S_IFDIR,
        !NSWorkspace.shared.isFilePackage(atPath: current.path)
      else { return nil }
      current = current.deletingLastPathComponent()
      if current.path == base.path { return candidate }
    }
    return nil
  }
  private func updateBranchWatches(_ active: Set<String>) {
    for path in Array(branchWatches.keys) where !active.contains(path) {
      branchWatches.removeValue(forKey: path)?.cancel()
    }
    for path in active where branchWatches[path] == nil {
      guard branchWatches.count < 96 else { break }
      let fd = open(path, O_EVTONLY | O_NOFOLLOW | O_DIRECTORY)
      if fd < 0 { continue }
      let watcher = DispatchSource.makeFileSystemObjectSource(
        fileDescriptor: fd, eventMask: [.write, .rename, .delete, .revoke, .attrib, .extend],
        queue: .main)
      watcher.setEventHandler { [weak self, weak watcher] in
        guard let self = self else { return }
        if let event = watcher?.data, !event.intersection([.rename, .delete, .revoke]).isEmpty {
          self.branchWatches.removeValue(forKey: path)?.cancel()
        }
        NSObject.cancelPreviousPerformRequests(
          withTarget: self, selector: #selector(self.reload), object: nil)
        self.perform(#selector(self.reload), with: nil, afterDelay: 0.16)
      }
      watcher.setCancelHandler { Darwin.close(fd) }
      branchWatches[path] = watcher
      watcher.resume()
    }
  }
  static let dropTypes = BrowserDrop.types
  private var dropCache: (sequence: Int, change: Int, content: BrowserDrop.Content)?
  private var failed = false
  private var size: CGFloat = 62
  private var cell: NSSize { NSSize(width: max(108, size + 36), height: size + 48) }
  private var cols: Int { max(1, Int((bounds.width - 20) / cell.width)) }
  private var rows: Int { max(1, Int((canvasHeight - iconSearchHeight - 24) / cell.height)) }
  private var capacity: Int { rows * cols }
  private var pages: Int { max(1, (urls.count + capacity - 1) / capacity) }
  private var key: String { "IconPositions:" + (folder?.path ?? "") }
  private var firstChosen: URL? {
    selection.isEmpty ? nil : urls.first(where: selection.contains)
  }
  private var chosen: [URL] {
    selection.isEmpty ? [] : urls.filter(selection.contains)
  }
  // Transfer a selected subtree once even when its visible children are selected too.
  private var transferSelection: [URL] {
    let entries = chosen
    guard entries.count > 1 else { return entries }
    let paths = Set(entries.map { $0.path })
    return entries.filter { u in
      var cursor = u.deletingLastPathComponent()
      while cursor.path != "/" && cursor.path != folder?.path {
        if paths.contains(cursor.path) { return false }
        cursor = cursor.deletingLastPathComponent()
      }
      return true
    }
  }
  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override init(frame: NSRect) {
    super.init(frame: frame)
    addSubview(scroller)
    registerForDraggedTypes(Self.dropTypes)
    let s = UserDefaults.standard.double(forKey: "CanvasIconSize")
    if s >= 40 && s <= 94 { size = CGFloat(s) }
  }
  required init?(coder: NSCoder) { fatalError() }
  deinit {
    watch?.cancel()
    cutTimer?.invalidate()
    branchWatches.values.forEach { $0.cancel() }
  }
  private struct DesktopLayout: Codable {
    let list, opaque, descending: Bool
    let sort: Int
    let size: CGFloat
    var panel: [Double]
    let order: [Int]
    let hidden: Set<Int>
    let weights: [CGFloat]

    var valid: Bool {
      (0..<5).contains(sort) && (40...94).contains(size)
        && DesktopView.validPanel(panel)
        && order.sorted() == Array(0..<5) && hidden.count < 5 && hidden.isSubset(of: order)
        && weights.count == 5 && weights.allSatisfy { $0 > 0 && $0 <= 101 }
    }
  }

  private static let sharedLayoutKey = "DeskFolderSharedLayout"

  private func saveLayout() {
    let layout = DesktopLayout(
      list: isListMode, opaque: hasOpaqueListBackground, descending: descending,
      sort: sortIndex, size: size, panel: panelValues, order: order, hidden: hiddenColumns,
      weights: columnWeights)
    guard layout.valid, let data = try? JSONEncoder().encode(layout) else { return }
    UserDefaults.standard.set(data, forKey: Self.sharedLayoutKey)
    UserDefaults.standard.set(panelValues, forKey: Self.panelBackupKey)
  }

  private func restoreLayout(_ root: URL) {
    // On upgrade, migrate the last active desktop once. Icon coordinates remain per folder.
    func read(_ key: String) -> DesktopLayout? {
      guard let data = UserDefaults.standard.data(forKey: key),
        var layout = try? JSONDecoder().decode(DesktopLayout.self, from: data)
      else { return nil }
      if !Self.validPanel(layout.panel) { layout.panel = panelValues }
      return layout.valid ? layout : nil
    }
    let shared = read(Self.sharedLayoutKey)
    defer { if shared == nil { saveLayout() } }
    guard let layout = shared ?? read("DeskFolderLayout:" + root.path) else { return }
    isListMode = layout.list
    hasOpaqueListBackground = layout.opaque
    descending = layout.descending
    sortIndex = layout.sort
    size = layout.size
    panelValues = layout.panel
    order = layout.order
    hiddenColumns = layout.hidden
    columnWeights = layout.weights
  }

  func setFolder(_ url: URL) {
    let root = url.standardizedFileURL
    if rootFolder?.path == root.path, folder != nil {
      reload()
      return
    }
    expandedPaths.removeAll()
    finishColumnResize()
    cancelPanelGesture()
    if rootFolder == nil { restoreLayout(root) }
    rootFolder = root
    parents.removeAll()
    visit(root)
  }
  private func visit(_ url: URL) {
    endSearch()
    cancelPendingRename()
    NSObject.cancelPreviousPerformRequests(
      withTarget: self, selector: #selector(reload), object: nil)
    keyboardItem = nil
    pressed = nil
    rubber = nil
    original = []
    targetFolder = nil
    window?.invalidateCursorRects(for: self)
    scrollY = 0
    anchor = nil
    endRename(false)
    folder = url.standardizedFileURL
    selection.removeAll()
    positions = UserDefaults.standard.dictionary(forKey: key) as? [String: [Double]] ?? [:]
    page = 0
    watch?.cancel()
    watch = nil
    let fd = open(url.path, O_EVTONLY)
    if fd >= 0 {
      let source = DispatchSource.makeFileSystemObjectSource(
        fileDescriptor: fd, eventMask: [.write, .rename, .delete, .revoke, .attrib, .extend],
        queue: .main)
      source.setEventHandler { [weak self] in
        guard let self = self else { return }
        NSObject.cancelPreviousPerformRequests(
          withTarget: self, selector: #selector(self.reload), object: nil)
        self.perform(#selector(self.reload), with: nil, afterDelay: 0.16)
      }
      source.setCancelHandler { Darwin.close(fd) }
      watch = source
      source.resume()
    }
    reload()
  }
  @objc private func reload() {
    guard let root = folder else { return }
    let sortKeys: [URLResourceKey] = [
      .contentModificationDateKey, .fileSizeKey, .localizedTypeDescriptionKey, .addedToDirectoryDateKey,
    ]
    let keys: Set<URLResourceKey>
    if isListMode {
      keys = Set(sortKeys + [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey])
    } else {
      keys = sortIndex == 0 ? [] : [sortKeys[sortIndex - 1]]
    }
    let prefetchKeys = Array(keys)
    fileIcons.removeAllObjects()
    rowLabels.removeAll(keepingCapacity: true)
    urls.removeAll(keepingCapacity: true)
    info.removeAll(keepingCapacity: true)
    depths.removeAll(keepingCapacity: true)
    expandable.removeAll(keepingCapacity: true)
    var active = Set<String>()
    func appendLevel(_ parent: URL, _ depth: Int) throws {
      let siblings = try FileManager.default.contentsOfDirectory(
        at: parent, includingPropertiesForKeys: prefetchKeys, options: .skipsHiddenFiles)
      if !keys.isEmpty { for u in siblings { info[u] = try? u.resourceValues(forKeys: keys) } }
      for u in sortEntries(siblings) {
        urls.append(u)
        guard isListMode else { continue }
        depths[u] = depth
        guard depth < maxDepth, let value = info[u], value.isDirectory == true,
          value.isSymbolicLink != true, value.isPackage != true
        else { continue }
        expandable.insert(u)
        guard expandedPaths.contains(u.path), directory(u) != nil else { continue }
        do {
          try appendLevel(u, depth + 1)
          active.insert(u.path)
        } catch {
          expandedPaths.remove(u.path)
          showFileMessage(ui("无法展开该文件夹，请检查权限和同步状态", "Unable to expand folder. Check permissions and sync status."))
        }
      }
    }
    do {
      try appendLevel(root, 0)
      failed = false
    } catch {
      urls = []
      failed = true
    }
    updateBranchWatches(active)
    if searchField != nil {
      unfilteredURLs = urls
      urls = filteredURLs(searchQuery)
    }
    if !selection.isEmpty { selection.formIntersection(urls) }
    arrange()
  }
  override func layout() {
    super.layout()
    arrange()
    inboxBadge?.frame = InboxBadge.frame(for: inboxDropRect)
    inboxReceipt?.frame = InboxBadge.frame(for: inboxDropRect)
    window?.invalidateCursorRects(for: self)
  }
  private func bounded(_ p: NSPoint) -> NSRect {
    NSRect(
      x: min(max(0, p.x), max(0, bounds.width - cell.width)),
      y: min(max(0, p.y), max(0, canvasHeight - cell.height)), width: cell.width,
      height: cell.height)
  }
  private func arrange() {
    defer {
      notifyInteractionFrame()
      updateEditor()
      refreshTracking()
    }
    page = min(page, pages - 1)
    rects.removeAll(keepingCapacity: true)
    scroller.isHidden = !isListMode || scrollLimit <= 0
    if isListMode {
      let body = listContent
      searchField?.frame = NSRect(
        x: listFrame.minX + 10, y: headerBottom + 3, width: max(1, listFrame.width - 20), height: 24)
      scrollY = min(scrollLimit, max(0, scrollY))
      if !scroller.isHidden {
        let trackEnd = min(body.maxY, listFrame.maxY - resizeCorner)
        // Overlay the last column's padding. The outer 7 pt remain exclusively for resize.
        let center = listFrame.maxX - resizeInset - ListScroller.hitWidth / 2
        scroller.frame = NSRect(
          x: center - listScrollBarWidth / 2, y: body.minY, width: listScrollBarWidth,
          height: max(1, trackEnd - body.minY))
        scroller.knobProportion = body.height / (body.height + scrollLimit)
        scroller.doubleValue = Double(scrollY / scrollLimit)
      }
      let top = body.minY - scrollY
      for i in visibleRows(in: body) {
        rects[urls[i]] = NSRect(
          x: body.minX, y: top + CGFloat(i) * rowHeight, width: body.width, height: rowHeight)
      }
      needsDisplay = true
      return
    }
    if let field = searchField {
      let width = min(420, max(1, bounds.width - 24))
      field.frame = NSRect(x: bounds.midX - width / 2, y: 10, width: width, height: 26)
    }
    let visible = urls.dropFirst(page * capacity).prefix(capacity)
    // Only manually placed icons can overlap another grid cell.
    let useGrid = searchField != nil || positions.isEmpty
    let rowCount = rows
    let slotCount = useGrid ? visible.count : capacity
    var slots = (0..<slotCount).map { i in
      bounded(
        NSPoint(
          x: bounds.width - 10 - CGFloat(i / rowCount + 1) * cell.width,
          y: 10 + iconSearchHeight + CGFloat(i % rowCount) * cell.height))
    }
    if useGrid {
      for (url, slot) in zip(visible, slots) { rects[url] = slot }
      needsDisplay = true
      return
    }
    for url in visible {
      guard let pt = positions[url.lastPathComponent], pt.count == 2 else { continue }
      let r = bounded(NSPoint(x: pt[0], y: pt[1]))
      rects[url] = r
      if let i = slots.indices.min(by: {
        hypot(slots[$0].midX - r.midX, slots[$0].midY - r.midY)
          < hypot(slots[$1].midX - r.midX, slots[$1].midY - r.midY)
      }) {
        slots.remove(at: i)
      }
    }
    // Preserve grid order, using obstructed slots only when the page is full.
    var free = [NSRect]()
    var obstructed = [NSRect]()
    for slot in slots {
      let interior = slot.insetBy(dx: 8, dy: 8)
      if rects.values.contains(where: { $0.intersects(interior) }) {
        obstructed.append(slot)
      } else {
        free.append(slot)
      }
    }
    var available = (free + obstructed).makeIterator()
    for url in visible where rects[url] == nil { rects[url] = available.next() }
    needsDisplay = true
  }
  private func icon(_ r: NSRect) -> NSRect {
    if isListMode { return NSRect(x: treeIconX(r), y: r.minY + 3, width: 20, height: 20) }
    return NSRect(x: r.midX - size / 2, y: r.minY + 4, width: size, height: size)
  }
  override func draw(_ dirtyRect: NSRect) {
    NSColor(white: 0.5, alpha: 1.0 / 255.0).setFill()
    dirtyRect.fill(using: .copy)
    let lightSurface = self.lightSurface
    let surfaceInk: NSColor = lightSurface ? .black : .white
    let surfacePaper: NSColor = lightSurface ? .white : .black
    let shadow = NSShadow()
    shadow.shadowBlurRadius = 3
    shadow.shadowColor = surfacePaper.withAlphaComponent(lightSurface ? 0.85 : 1)
    shadow.shadowOffset = NSSize(width: 0, height: -1)
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    style.lineBreakMode = .byTruncatingMiddle
    let attrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: surfaceInk,
      .shadow: shadow, .paragraphStyle: style,
    ]
    if isListMode {
      drawList(attrs, lightSurface: lightSurface, surfaceInk: surfaceInk, surfacePaper: surfacePaper)
    } else {
      if !searchQuery.isEmpty, urls.isEmpty, !failed, let field = searchField {
        (ui("没有匹配的项目", "No matching items") as NSString).draw(
          in: field.frame.offsetBy(dx: 0, dy: 36), withAttributes: attrs)
      }
      for url in urls.dropFirst(page * capacity).prefix(capacity) {
        guard let r = rects[url], r.intersects(dirtyRect) else { continue }
        if selection.contains(url) || targetFolder == url {
          let target = targetFolder == url
          let tile = NSBezierPath(roundedRect: r.insetBy(dx: 2, dy: 2), xRadius: 9, yRadius: 9)
          (target
            ? NSColor.controlAccentColor.withAlphaComponent(0.55)
            : surfaceInk.withAlphaComponent(0.2)).setFill()
          tile.fill()
          surfaceInk.withAlphaComponent(target ? 0.95 : 0.44).setStroke()
          tile.lineWidth = target ? 2.5 : 1
          tile.stroke()
        }
        fileIcon(url).draw(
          in: icon(r), from: .zero, operation: .sourceOver,
          fraction: cutSet.contains(url) ? 0.4 : 1, respectFlipped: true, hints: nil)
        if url == editingURL { continue }
        (url.lastPathComponent as NSString).draw(
          in: NSRect(x: r.minX + 3, y: r.minY + size + 9, width: r.width - 6, height: 32),
          withAttributes: attrs)
      }
    }
    if let r = rubber {
      surfaceInk.withAlphaComponent(0.14).setFill()
      r.fill()
      surfaceInk.withAlphaComponent(0.65).setStroke()
      NSBezierPath(rect: r).stroke()
    }
    drawNavigation(attrs)
    drawListSelectionStatus(attrs)
    let overlayArea = isListMode ? listFrame : bounds
    if let state = pendingActions.last {
      let badge = NSRect(
        x: overlayArea.midX - 145, y: overlayArea.maxY - 88, width: 290, height: 42)
      surfacePaper.withAlphaComponent(0.86).setFill()
      NSBezierPath(roundedRect: badge, xRadius: 15, yRadius: 15).fill()
      (state.label as NSString).draw(in: badge.insetBy(dx: 6, dy: 12), withAttributes: attrs)
    }
    if (!isListMode && pages > 1) || failed {
      let s: String
      if failed {
        s = ui("无法访问文件夹 · 请从菜单栏重新选择", "Folder unavailable · Choose another from the menu bar")
      } else if selection.count > rects.keys.lazy.filter(selection.contains).count {
        s = ui("第 \(page + 1) / \(pages) 页 · 已选择 \(selection.count.formatted(.number)) 项（含其他页）", "Page \(page + 1) of \(pages) · \(selection.count.formatted(.number)) selected across pages")
      } else {
        s = ui("第 \(page + 1) / \(pages) 页 · Page Up / Down 翻页", "Page \(page + 1) of \(pages) · Page Up / Down")
      }
      (s as NSString).draw(
        in: NSRect(
          x: overlayArea.midX - 170, y: isListMode ? listContent.maxY - 22 : canvasHeight - 22,
          width: 340, height: 20), withAttributes: attrs)
    }
  }
  private func item(_ p: NSPoint) -> URL? {
    if isListMode {
      guard listContent.contains(p) else { return nil }
      let i = Int((p.y - listTop + scrollY) / rowHeight)
      return urls.indices.contains(i) ? urls[i] : nil
    }
    return urls.dropFirst(page * capacity).prefix(capacity).reversed().first {
      rects[$0]?.contains(p) == true
    }
  }
  func focus() {
    (window as? DesktopSurface)?.focusCanvas()
  }
  override func mouseDown(with e: NSEvent) {
    cancelPendingRename()
    // Record both endpoints of the drag in the same screen coordinate space.
    cancelPanelGesture()
    let localPointer = convert(e.locationInWindow, from: nil)
    focus()
    start = localPointer
    finishColumnResize()
    headerClick = false
    pressed = nil
    rubber = nil
    headerSource = nil
    headerDestination = nil
    clearListSelectionOnClick = false
    if isListMode, let edge = edges.first(where: { $0.rect.contains(start) }) {
      beginPanelGesture(e, edge: edge)
      return
    }
    if handleCrumb(start, event: e) { return }
    if isListMode, listFrame.contains(start), start.y < headerBottom {
      if e.modifierFlags.contains(.option) {
        beginPanelGesture(e, edge: nil)
        return
      }
      if beginColumnResize(at: start) { return }
      headerClick = true
      pressed = nil
      headerSource = headerSlot(start.x)
      headerDestination = nil
      return
    }
    pressed = item(start)
    original = e.modifierFlags.intersection([.command, .shift]).isEmpty ? [] : selection
    if let u = pressed {
      if isListMode, expandable.contains(u), let row = rects[u], disclosureRect(row).contains(start)
      {
        pressed = nil
        if e.clickCount == 1 { toggleBranch(u) }
        return
      }
      keyboardItem = u
      if e.clickCount == 2 {
        selection = [u]
        anchor = u
        pressed = nil
        needsDisplay = true
        openItem(u)
        return
      }
      if !isListMode || !hiddenColumns.contains(0), e.clickCount == 1, selection == [u],
        e.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
        let r = rects[u], nameHit(start, in: r)
      {
        renameCandidate = u
      }
      if e.modifierFlags.contains(.command) {
        selection.formSymmetricDifference([u])
      } else if e.modifierFlags.contains(.shift) {
        selectRange(from: anchor ?? u, through: u)
      } else if !selection.contains(u) {
        selection = [u]
      }
      if !e.modifierFlags.contains(.shift) { anchor = u }
    } else if isListMode {
      clearListSelectionOnClick = e.modifierFlags.intersection([.command, .shift]).isEmpty
    } else {
      selection = original
    }
    needsDisplay = true
  }
  override func pressureChange(with event: NSEvent) {
    guard event.stage == 2, let target = pressed,
      editor == nil, panelGesture == nil, resizingColumn == nil,
      item(convert(event.locationInWindow, from: nil)) == target
    else { return }
    cancelPendingRename()
    pressed = nil
    selection = [target]
    keyboardItem = target
    anchor = target
    renameItem()
  }
  override func mouseDragged(with e: NSEvent) {
    cancelPendingRename()
    clearListSelectionOnClick = false
    let p = convert(e.locationInWindow, from: nil)
    if panelGesture != nil {
      trackPanel(e)
      return
    }
    if let drag = resizingColumn {
      let delta = (p.x - start.x) * drag.scale
      let epsilon = min(drag.sum / 2, 0.001)
      let left = max(epsilon, min(drag.sum - epsilon, drag.startLeft + delta))
      columnWeights[drag.left] = left
      columnWeights[drag.right] = drag.sum - left
      updateEditor()
      needsDisplay = true
      return
    }
    if headerClick {
      if abs(p.x - start.x) > 4 || headerDestination != nil {
        headerDestination = headerSlot(p.x)
        needsDisplay = true
      }
      return
    }
    if let u = pressed {
      guard activeFileDrag == nil, selection.contains(u), let origin = rects[u],
        hypot(p.x - start.x, p.y - start.y) > 4
      else { return }
      let files = transferSelection
      if !files.isEmpty {
        let items = files.map { url in
          let draggingItem = NSDraggingItem(pasteboardWriter: url as NSURL)
          let visible = rects[url]
          draggingItem.setDraggingFrame(icon(visible ?? origin),
            contents: visible == nil ? nil : fileIcon(url))
          return draggingItem
        }
        activeFileDrag = (files, e.modifierFlags.contains(.option))
        beginDraggingSession(with: items, event: e, source: self)
      }
    } else if !isListMode {
      let r = NSRect(
        x: min(p.x, start.x), y: min(p.y, start.y), width: abs(p.x - start.x),
        height: abs(p.y - start.y))
      rubber = r
      selection = original.union(rects.filter { $0.value.intersects(r) }.keys)
      needsDisplay = true
    }
  }
  override func mouseUp(with e: NSEvent) {
    if clearListSelectionOnClick {
      selection.removeAll()
      anchor = nil
      keyboardItem = nil
      clearListSelectionOnClick = false
    }
    if panelGesture != nil {
      trackPanel(e)
      return
    }
    if resizingColumn != nil {
      finishColumnResize()
      return
    }
    if headerClick {
      defer {
        headerClick = false
        headerSource = nil
        headerDestination = nil
        needsDisplay = true
      }
      var visible = visibleColumns
      guard let from = headerSource, visible.indices.contains(from) else { return }
      if let to = headerDestination, visible.indices.contains(to) {
        let id = visible.remove(at: from)
        visible.insert(id, at: to)
        var cursor = visible.makeIterator()
        order = order.map { hiddenColumns.contains($0) ? $0 : (cursor.next() ?? $0) }
        saveColumns()
      } else {
        let p = convert(e.locationInWindow, from: nil)
        if listFrame.contains(p), p.y < headerBottom, headerSlot(p.x) == from { sortBy(visible[from]) }
      }
      return
    }
    if let u = pressed, e.modifierFlags.intersection([.command, .shift]).isEmpty {
      selection = [u]
    }
    if let u = renameCandidate, pressed == u, let r = rects[u],
      nameHit(convert(e.locationInWindow, from: nil), in: r)
    {
      scheduleRename(u)
    }
    renameCandidate = nil
    pressed = nil
    rubber = nil
    needsDisplay = true
  }
  private var activeFileDrag: (files: [URL], copyingOutside: Bool)?
  func draggingSession(
    _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
  ) -> NSDragOperation {
    guard let drag = activeFileDrag else { return [] }
    // The outside mask can be cached per session. Capture Option before the drag starts.
    if context == .outsideApplication { return drag.copyingOutside ? .copy : .move }
    return [.move, .copy]
  }
  func draggingSession(
    _ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation
  ) {
    activeFileDrag = nil
    pressed = nil
    clearDropTargets()
    // Finder owns external file moves. Never remove a source from this callback.
    if operation == .move { reload() }
  }

  private var inboxPath: String? { UserDefaults.standard.string(forKey: "DeskFolderInboxPath") }
  static let wholeDesktopDropKey = "DeskFolderListWholeDesktopDrop"
  static let desktopDropPathKey = "DeskFolderListDesktopDropPath"

  static func desktopDropDestination(current: URL, configured: Any?) -> URL? {
    guard let configured else { return current }
    guard let path = configured as? String, path.hasPrefix("/") else { return nil }
    var directory: ObjCBool = false
    let fm = FileManager.default
    guard fm.fileExists(atPath: path, isDirectory: &directory), directory.boolValue,
      fm.isReadableFile(atPath: path), fm.isWritableFile(atPath: path), access(path, X_OK) == 0
    else { return nil }
    return URL(fileURLWithPath: path, isDirectory: true)
  }
  private weak var inboxBadge: InboxBadge?
  private weak var inboxReceipt: InboxBadge?
  private var dragInboxPath: String? {
    didSet {
      guard oldValue != dragInboxPath else { return }
      inboxBadge?.removeFromSuperview()
      if dragInboxPath != nil {
        inboxReceipt?.removeFromSuperview()
        let badge = InboxBadge(rect: inboxDropRect)
        addSubview(badge)
        inboxBadge = badge
      }
    }
  }
  private var overInbox = false {
    didSet { if oldValue != overInbox { inboxBadge?.setOpen(overInbox) } }
  }
  private var inboxDropRect: NSRect {
    let area = isListMode ? listFrame : bounds
    return NSRect(x: area.maxX - 80, y: area.maxY - 76, width: 60, height: 60)
  }

  private func showInboxReceipt(_ image: NSImage) {
    guard window?.isVisible == true, dragInboxPath == nil || overInbox else { return }
    inboxReceipt?.removeFromSuperview()
    let receipt = InboxBadge(rect: inboxDropRect)
    addSubview(receipt)
    inboxReceipt = receipt
    receipt.receive(image)
  }

  var trackingListGesture: Bool {
    panelGesture != nil || resizingColumn != nil || headerClick || pressed != nil
      || activeFileDrag != nil || scroller.hitPart != .noPart
  }
  private(set) var isReceivingFileDrag = false
  private func clearDropTargets() {
    isReceivingFileDrag = false
    dropCache = nil
    targetFolder = nil
    dragInboxPath = nil
    overInbox = false
    needsDisplay = true
  }

  private func checkedInbox(_ path: String) -> URL? {
    var directory: ObjCBool = false
    guard path.hasPrefix("/"), path == inboxPath,
      FileManager.default.fileExists(atPath: path, isDirectory: &directory), directory.boolValue,
      FileManager.default.isWritableFile(atPath: path)
    else {
      DispatchQueue.main.async { [weak self] in
        self?.showFileMessage(ui("待整理文件夹不可用，请从菜单栏重新选择。", "Inbox unavailable. Choose another folder from the menu bar."))
      }
      return nil
    }
    return URL(fileURLWithPath: path, isDirectory: true)
  }

  @objc private func moveToInbox() {
    guard let path = inboxPath, let destination = checkedInbox(path) else { return }
    collect(transferSelection, in: destination)
  }

  private func collect(_ sources: [URL], in destination: URL) {
    guard let first = sources.first else { return }
    let image = fileIcon(first)
    ops.move(sources, to: destination, didMoveAll: { [weak self] in
      self?.showInboxReceipt(image)
    }, done: feedback(ui("移动到待整理", "Move to Inbox"), count: sources.count))
  }

  private func files(_ pb: NSPasteboard) -> [URL] {
    let objects =
      pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ?? []
    let urls = objects.compactMap { ($0 as? NSURL).map { $0 as URL } }.filter { $0.isFileURL }
    if !urls.isEmpty { return urls }
    let raw = (pb.pasteboardItems ?? []).compactMap { $0.string(forType: .fileURL) }.compactMap {
      URL(string: $0)
    }.filter { $0.isFileURL }
    if !raw.isEmpty { return raw }
    let names = pb.propertyList(forType: BrowserDrop.legacyFiles) as? [String] ?? []
    return names.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0) }
  }
  private func dropContent(_ sender: NSDraggingInfo) -> BrowserDrop.Content {
    let sequence = sender.draggingSequenceNumber
    let board = sender.draggingPasteboard
    let change = board.changeCount
    if let cached = dropCache, cached.sequence == sequence, cached.change == change {
      return cached.content
    }
    let content = BrowserDrop.inspect(board)
    dropCache = (sequence, change, content)
    return content
  }

  private func offer(_ sender: NSDraggingInfo) -> NSDragOperation {
    let outside = sender.draggingDestinationWindow !== window
    guard !failed, folder != nil else { return [] }
    if outside {
      guard isListMode, sender.draggingSource as? DesktopView !== self,
        UserDefaults.standard.bool(forKey: Self.wholeDesktopDropKey) else { return [] }
    }
    let content: BrowserDrop.Content = sender.draggingSource as? DesktopView === self
      ? .files : dropContent(sender)
    return content.operation(
      sender.draggingSourceOperationMask, preferCopy: NSEvent.modifierFlags.contains(.option))
  }

  private func receivesInInbox(_ sender: NSDraggingInfo, at point: NSPoint) -> Bool {
    dragInboxPath != nil && sender.draggingDestinationWindow === window && inboxDropRect.contains(point)
  }

  private func dropPoint(_ sender: NSDraggingInfo) -> NSPoint {
    guard sender.draggingDestinationWindow === window else { return .zero }
    return convert(sender.draggingLocation, from: nil)
  }

  private func importBrowserDrop(_ pb: NSPasteboard, to destination: URL, inInbox: Bool) -> Bool {
    do {
      let accepted = try BrowserDrop.receive(pb, to: destination) { [weak self] saved in
        guard let self else { return }
        guard saved else { self.showFileMessage(ui("拖入失败，请检查来源文件和目标文件夹", "Drop failed. Check the source and destination.")); return }
        self.reload()
        if inInbox, let image = self.menuSymbol("doc.fill") { self.showInboxReceipt(image) }
      }
      if !accepted { showFileMessage(ui("未收到可保存的文件或图片", "No supported files or images received")) }
      return accepted
    } catch {
      showFileMessage(ui("无法准备接收文件，请检查目标文件夹和可用空间", "Cannot receive files. Check the destination and free space."))
      return false
    }
  }

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    cancelPendingRename()
    clearDropTargets()
    return draggingUpdated(sender)
  }
  override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    let operation = offer(sender)
    isReceivingFileDrag = !operation.isEmpty && sender.draggingDestinationWindow === window
    if !operation.isEmpty, dragInboxPath == nil, let path = inboxPath {
      dragInboxPath = path
      needsDisplay = true
    }
    let point = dropPoint(sender)
    let inTray = !operation.isEmpty && receivesInInbox(sender, at: point)
    let target =
      !operation.isEmpty && !inTray && sender.draggingSource as? DesktopView === self
      ? eligibleFolder(at: point) : nil
    if target != targetFolder || overInbox != inTray {
      overInbox = inTray
      targetFolder = target
      needsDisplay = true
    }
    return operation
  }
  override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
    let ready = !offer(sender).isEmpty
    if !ready { clearDropTargets() }
    return ready
  }
  override func draggingExited(_ sender: NSDraggingInfo?) { clearDropTargets() }
  override func draggingEnded(_ sender: NSDraggingInfo) { clearDropTargets() }
  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    defer { clearDropTargets() }
    let operation = offer(sender)
    guard !operation.isEmpty else { return false }
    let p = dropPoint(sender)
    var inbox: URL?
    if let path = dragInboxPath, receivesInInbox(sender, at: p) {
      guard let checked = checkedInbox(path) else { return false }
      inbox = checked
    }
    if sender.draggingSource as? DesktopView === self {
      guard let sources = activeFileDrag?.files, !sources.isEmpty else { return false }
      if operation == .copy {
        guard let target = inbox ?? eligibleFolder(at: p) ?? folder else { return false }
        let image = inbox == nil ? nil : sources.first.map(fileIcon)
        ops.copy(sources, to: target, didCopyAll: { [weak self] in
          if let image { self?.showInboxReceipt(image) }
        }, done: feedback(ui("复制", "Copy"), count: sources.count))
        return true
      }
      if let inbox {
        collect(sources, in: inbox)
        return true
      }
      if let target = eligibleFolder(at: p) {
        ops.move(sources, to: target, done: feedback(ui("移动", "Move"), count: sources.count))
        return true
      }
      if isListMode || searchField != nil { return false }
      for u in sources {
        guard let r = rects[u] else { continue }
        let moved = bounded(NSPoint(x: r.minX + p.x - start.x, y: r.minY + p.y - start.y))
        positions[u.lastPathComponent] = [Double(moved.minX), Double(moved.minY)]
      }
      UserDefaults.standard.set(positions, forKey: key)
      arrange()
      return true
    }
    guard let root = folder else { return false }
    let destination: URL
    if sender.draggingDestinationWindow === window {
      destination = inbox ?? eligibleFolder(at: p, excludeSelection: false) ?? root
    } else {
      guard let target = Self.desktopDropDestination(
        current: root, configured: UserDefaults.standard.object(forKey: Self.desktopDropPathKey))
      else {
        showFileMessage(ui("桌面拖入目录不可用，请在设置中重新选择或恢复默认。", "Drop destination unavailable. Choose another or reset it in Settings."))
        return false
      }
      destination = target
    }
    let incoming: [URL]
    switch dropContent(sender) {
    case .files: incoming = BrowserDrop.directFiles(sender.draggingPasteboard)
    case .browser:
      return importBrowserDrop(sender.draggingPasteboard, to: destination, inInbox: inbox != nil)
    case .unsupported: return false
    }
    guard !incoming.isEmpty else {
      showFileMessage(ui("无法读取拖入的本地文件", "Unable to read dropped files"))
      return false
    }
    let image = inbox == nil ? nil : incoming.first.map(fileIcon)
    if operation == .copy {
      ops.copy(incoming, to: destination, didCopyAll: { [weak self] in
        if let image { self?.showInboxReceipt(image) }
      }, done: feedback(ui("复制", "Copy"), count: incoming.count))
      return true
    }
    let moved = ops.moveExternalDrop(incoming, to: destination)
    if moved, let image { showInboxReceipt(image) }
    reload()
    return moved
  }
  func menuSymbol(_ name: String) -> NSImage? {
    NSImage(systemSymbolName: name, accessibilityDescription: nil)
      ?? NSImage(systemSymbolName: "circle", accessibilityDescription: nil)
  }
  private func columnIcon(_ id: Int) -> NSImage? {
    menuSymbol(["textformat", "clock", "ruler", "square.grid.2x2", "calendar.badge.plus"][id])
  }
  private func compressionName(_ url: URL) -> String {
    let name = url.lastPathComponent
    let font = NSFont.menuFont(ofSize: 0)
    func fits(_ text: String) -> Bool {
      (ui("压缩“", "Compress “") + text + "”" as NSString).size(withAttributes: [.font: font]).width <= 155
    }
    if fits(name) { return name }
    let chars = Array(name)
    let extCount = url.pathExtension.isEmpty ? 0 : url.pathExtension.count + 1
    var tail = min(chars.count - 1, max(5, extCount))
    while tail > 0 && !fits(String(chars.prefix(1)) + "…" + String(chars.suffix(tail))) {
      tail -= 1
    }
    let ending = "…" + String(chars.suffix(tail))
    var prefix = ""
    for character in chars.dropLast(tail) {
      let next = prefix + String(character)
      if !fits(next + ending) { break }
      prefix = next
    }
    return prefix + ending
  }
  private var activeSharePicker: NSSharingServicePicker?
  private var shareRequested = false
  @objc private func requestShare() { shareRequested = true }
  private func showSharePicker(_ urls: [URL], at click: NSPoint) {
    DispatchQueue.main.async { [weak self] in
      guard let self, self.window?.isVisible == true else { return }
      let rect = self.visibleRect
      guard rect.width >= 2, rect.height >= 2 else { return }
      let anchor = NSRect(
        x: min(max(rect.minX, click.x), rect.maxX - 2),
        y: min(max(rect.minY, click.y), rect.maxY - 2), width: 2, height: 2)
      let picker = NSSharingServicePicker(items: urls)
      self.activeSharePicker = picker
      picker.show(relativeTo: anchor, of: self, preferredEdge: .maxY)
    }
  }
  private(set) var trackingContextMenu = false
  private func showContextMenu(_ menu: NSMenu, event: NSEvent) {
    trackingContextMenu = true
    defer { trackingContextMenu = false }
    NSMenu.popUpContextMenu(menu, with: event, for: self)
  }

  override func rightMouseDown(with e: NSEvent) {
    cancelPendingRename()
    focus()
    let hit = convert(e.locationInWindow, from: nil)
    if isListMode, listFrame.contains(hit), hit.y < headerBottom {
      let menu = columnsMenu()
      menu.addItem(.separator())
      addListBackgroundItem(to: menu)
      showContextMenu(menu, event: e)
      return
    }
    if let u = item(convert(e.locationInWindow, from: nil)) {
      if !selection.contains(u) { selection = [u] }
    } else {
      selection = []
    }
    needsDisplay = true
    let m = NSMenu()
    func add(_ name: String, _ action: Selector, icon: String) {
      let item = m.addItem(withTitle: name, action: action, keyEquivalent: "")
      item.target = self
      item.image = menuSymbol(icon)
    }
    let targets = chosen
    if !targets.isEmpty {
      add(ui("打开", "Open"), #selector(openItems), icon: "arrow.up.right.square")
      appendOpenWith(to: m, urls: targets)
      m.addItem(.separator())
      if inboxPath != nil { add(ui("移动到待整理", "Move to Inbox"), #selector(moveToInbox), icon: "tray.and.arrow.down") }
      add(ui("移到废纸篓", "Move to Trash"), #selector(discard), icon: "trash")
      m.addItem(.separator())
      add(ui("显示简介", "Get Info"), #selector(showItemInfo), icon: "info.circle")
      if targets.count == 1 {
        add(ui("重新命名", "Rename"), #selector(renameItem), icon: "pencil")
      } else {
        add(ui("批量重命名…", "Batch Rename…"), #selector(batchRename), icon: "pencil")
      }
      add(ui("用所选项目新建文件夹…", "New Folder with Selection…"), #selector(groupSelection), icon: "folder.badge.plus")
      if ops.canUndo { add(ui("撤销上次移动或改名", "Undo Last Move or Rename"), #selector(undoFiles), icon: "arrow.uturn.backward") }
      let compressTitle =
        targets.count == 1
        ? ui("压缩“", "Compress “") + compressionName(targets[0]) + "”"
        : ui("压缩 \(targets.count) 个项目", "Compress \(targets.count) Items")
      add(compressTitle, #selector(compressItems), icon: "archivebox")
      add(ui("创建副本", "Duplicate"), #selector(duplicateItems), icon: "plus.square.on.square")
      add(ui("在访达中显示", "Show in Finder"), #selector(reveal), icon: "folder")
      m.addItem(.separator())
      add(ui("拷贝", "Copy"), #selector(copyItems), icon: "doc.on.doc")
      add(ui("拷贝文件路径", "Copy File Path"), #selector(copyPaths), icon: "link")
      add(ui("共享…", "Share…"), #selector(requestShare), icon: "square.and.arrow.up")
      let serviceItem = appendThirdPartyActions(to: m, urls: targets)
      shareRequested = false
      showContextMenu(m, event: e)
      if shareRequested {
        shareRequested = false
        showSharePicker(targets, at: hit)
      }
      serviceItem?.submenu = nil
      return
    }
    if !parents.isEmpty {
      add(ui("返回上一级", "Go Up"), #selector(upDirectory), icon: "arrow.up")
      add(ui("返回桌面", "Back to Desktop"), #selector(backToRoot), icon: "desktopcomputer")
      m.addItem(.separator())
    }
    checkCut()
    if !files(.general).isEmpty {
      add(cutSet.isEmpty ? ui("粘贴项目", "Paste Items") : ui("移动剪切的项目到此处", "Move Cut Items Here"), #selector(pasteItems), icon: "doc.on.clipboard")
      if cutSet.isEmpty {
        add(ui("移动项目到此处", "Move Items Here"), #selector(moveClipboard), icon: "arrow.right.square")
      }
    }
    if ops.canUndo { add(ui("撤销上次移动或改名", "Undo Last Move or Rename"), #selector(undoFiles), icon: "arrow.uturn.backward") }
    add(ui("新建文件夹", "New Folder"), #selector(newFolder), icon: "folder.badge.plus")
    if !urls.isEmpty {
      add(isListMode ? ui("全选当前结果", "Select All Results") : ui("全选本页", "Select This Page"), #selector(selectCurrentPage), icon: "checkmark.square")
      m.items.last?.keyEquivalent = "a"
      m.items.last?.keyEquivalentModifierMask = .command
      if !isListMode && pages > 1 {
        add(ui("全选所有页", "Select All Pages"), #selector(selectAllResults), icon: "checkmark.square.on.square")
        m.items.last?.keyEquivalent = "a"
        m.items.last?.keyEquivalentModifierMask = [.command, .option]
      }
    }
    let searchTitle = isListMode ? ui("搜索当前列表", "Search List") : ui("搜索桌面图标", "Search Icons")
    add(searchField == nil ? searchTitle : ui("关闭搜索", "Close Search"), #selector(toggleSearch), icon: "magnifyingglass")
    if let item = m.items.last { searchShortcut?.configureMenuItem(item) }
    m.addItem(.separator())
    add(
      isListMode ? ui("切换为图标", "Switch to Icon View") : ui("切换为列表", "Switch to List View"), #selector(toggleListMode),
      icon: isListMode ? "square.grid.2x2" : "list.bullet")
    if isListMode {
      let parent = m.addItem(withTitle: ui("显示列", "Show Columns"), action: nil, keyEquivalent: "")
      parent.image = menuSymbol("rectangle.split.3x1")
      parent.submenu = columnsMenu()
      addListBackgroundItem(to: m)
    }
    let sortMenu = NSMenu()
    for i in titles.indices {
      let item = sortMenu.addItem(
        withTitle: titles[i] + (i == sortIndex ? (descending ? "  ↓" : "  ↑") : ""),
        action: #selector(chooseSort(_:)), keyEquivalent: "")
      item.target = self
      item.tag = i
      item.image = columnIcon(i)
      item.state = i == sortIndex ? .on : .off
    }
    let parent = m.addItem(withTitle: ui("排序方式", "Sort By"), action: nil, keyEquivalent: "")
    parent.image = menuSymbol("arrow.up.arrow.down")
    parent.submenu = sortMenu
    if !isListMode {
      add(ui("按名称整理", "Arrange by Name"), #selector(reset), icon: "textformat.abc")
      add(ui("放大图标", "Larger Icons"), #selector(larger), icon: "plus.magnifyingglass")
      add(ui("缩小图标", "Smaller Icons"), #selector(smaller), icon: "minus.magnifyingglass")
    }
    add(ui("刷新", "Refresh"), #selector(reload), icon: "arrow.clockwise")
    showContextMenu(m, event: e)
  }
  override func validRequestor(
    forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?
  ) -> Any? {
    if returnType == nil, firstChosen != nil, let type = sendType,
      DesktopView.serviceTypes.contains(type)
    {
      return self
    }
    return super.validRequestor(forSendType: sendType, returnType: returnType)
  }
  @objc func writeSelection(to pasteboard: NSPasteboard, types: [NSPasteboard.PasteboardType])
    -> Bool
  {
    writeServiceSelection(chosen, to: pasteboard, types: types)
  }
  @objc private func openItems() {
    let targets = chosen
    if targets.count == 1, let u = targets.first {
      openItem(u)
      return
    }
    for u in targets { openWithSystem(u) }
  }
  @objc private func showItemInfo() { presentFileInformation(chosen) }
  @objc private func duplicateItems() {
    ops.duplicate(transferSelection) { [weak self] in self?.reload() }
  }
  @objc private func compressItems() {
    let urls = transferSelection
    guard let first = urls.first, let folder else { return }
    let destination = urls.count == 1 ? first.deletingLastPathComponent() : folder
    ops.compress(urls, to: destination) { [weak self] in self?.reload() }
  }
  private var previewURLs: [URL] = []
  private var previewIndex = 0
  private var previewKeyMonitor: Any?
  var canSupplyQuickLook: Bool { !previewURLs.isEmpty }
  var isPreviewing: Bool {
    guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared()
    else { return false }
    return panel.isVisible && panel.dataSource === self
  }

  @discardableResult
  func closeQuickLook() -> Bool {
    guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(),
      panel.isVisible, panel.dataSource === self
    else { return false }
    panel.orderOut(nil)
    return true
  }

  func beginPreviewNavigation(in panel: QLPreviewPanel) {
    endPreviewNavigation()
    // Quick Look renderers can consume arrows before the delegate sees them.
    previewKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) {
      [weak self, weak panel] event in
      guard let self, let panel, panel.isVisible, panel.dataSource === self,
        event.window === panel
          || (event.window === self.window && self.window?.firstResponder === self),
        self.movePreview(with: event, in: panel)
      else { return event }
      return nil
    }
  }

  func endPreviewNavigation() {
    if let previewKeyMonitor { NSEvent.removeMonitor(previewKeyMonitor) }
    previewKeyMonitor = nil
  }

  static func adjacentPreviewIndex(current: Int, count: Int, keyCode: UInt16) -> Int? {
    guard current >= 0, current < count, keyCode == 125 || keyCode == 126 else { return nil }
    let next = current + (keyCode == 125 ? 1 : -1)
    return (0..<count).contains(next) ? next : nil
  }

  private func movePreview(with event: NSEvent, in panel: QLPreviewPanel) -> Bool {
    guard event.type == .keyDown, event.keyCode == 125 || event.keyCode == 126,
      event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
    else { return false }

    let index = panel.currentPreviewItemIndex
    guard previewURLs.indices.contains(index),
      let current = urls.firstIndex(of: previewURLs[index]),
      let next = Self.adjacentPreviewIndex(
        current: current, count: urls.count, keyCode: event.keyCode)
    else { return true }

    cancelPendingRename()
    let target = urls[next]
    selection = [target]
    keyboardItem = target
    anchor = target
    showItem(target)
    previewURLs = [target]
    previewIndex = 0
    loadPreviewSelection(in: panel)
    return true
  }

  func loadPreviewSelection(in panel: QLPreviewPanel) {
    panel.reloadData()
    panel.currentPreviewItemIndex = previewIndex
  }

  private func toggleQuickLook() {
    if closeQuickLook() { return }
    let items = chosen
    guard !items.isEmpty, let window else { return }
    previewURLs = items
    previewIndex = keyboardItem.flatMap { items.firstIndex(of: $0) } ?? 0
    window.makeMain()
    window.makeKey()
    window.makeFirstResponder(self)
    guard let panel = QLPreviewPanel.shared() else {
      ops.previewWithSystemTool(items)
      return
    }
    // Quick Look may only request control when the shared panel is ordered in.
    if panel.dataSource === self {
      loadPreviewSelection(in: panel)
    } else {
      panel.updateController()
    }
    panel.makeKeyAndOrderFront(nil)
    if panel.dataSource !== self { panel.updateController() }
    DispatchQueue.main.async { [weak self, weak panel] in
      guard let self, let panel, panel.isVisible, panel.dataSource == nil,
        self.previewURLs == items
      else { return }
      panel.orderOut(nil)
      self.ops.previewWithSystemTool(items)
    }
  }

  func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewURLs.count }

  func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
    guard previewURLs.indices.contains(index) else { return nil }
    return previewURLs[index] as NSURL
  }

  func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
    if movePreview(with: event, in: panel) { return true }
    guard event.type == .keyDown, event.keyCode == 49 else { return false }
    if !event.isARepeat { panel.orderOut(nil) }
    return true
  }

  func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: QLPreviewItem!) -> NSRect
  {
    guard let url = item.previewItemURL, let row = rects[url], let window, window.isVisible else {
      return .zero
    }
    let frame = icon(row)
    let viewport = isListMode ? visibleRect.intersection(listContent) : visibleRect
    guard viewport.contains(frame) else { return .zero }
    return window.convertToScreen(convert(frame, to: nil))
  }

  func previewPanel(
    _ panel: QLPreviewPanel!, transitionImageFor item: QLPreviewItem!,
    contentRect: UnsafeMutablePointer<NSRect>!
  ) -> Any! {
    guard let url = item.previewItemURL else { return nil }
    let image = fileIcon(url)
    contentRect?.pointee = NSRect(origin: .zero, size: image.size)
    return image
  }
  @objc private func reveal() { NSWorkspace.shared.activateFileViewerSelecting(chosen) }
  @objc private func copyPaths() {
    let paths = chosen.map { $0.standardizedFileURL.path }
    guard !paths.isEmpty else { return }
    let board = NSPasteboard.general
    board.clearContents()
    let ok = board.setString(paths.joined(separator: "\n"), forType: .string)
    showFileMessage(ok ? ui("已拷贝 \(paths.count) 条文件路径", "Paths copied: \(paths.count)") : ui("无法写入剪贴板", "Cannot write to the clipboard"))
  }
  private struct CutIdentity: Equatable {
    let device: dev_t
    let inode: ino_t
    init?(_ u: URL) {
      var metadata = stat()
      guard u.isFileURL, u.path != "/", lstat(u.path, &metadata) == 0 else { return nil }
      device = metadata.st_dev
      inode = metadata.st_ino
    }

    func changed(at url: URL) -> Bool {
      var metadata = stat()
      if lstat(url.path, &metadata) != 0 {
        // Temporary access errors do not prove that a file moved.
        return errno == ENOENT || errno == ENOTDIR
      }
      return device != metadata.st_dev || inode != metadata.st_ino
    }
  }
  private var cutItemsByURL = [URL: CutIdentity]()
  private var cutOrder = [URL]()
  private var cutSet = Set<URL>()
  private var cutGeneration: Int?
  private var cutTimer: Timer?
  private var cutScanInProgress = false
  private var movingGeneration: Int?
  private var finderPasteIntact = false
  private var finderCut: FinderPasteBridge?
  private enum CutOrigin { case desktop, finderShortcut }
  private var cutOrigin = CutOrigin.desktop
  private var latestFinderCut = ui("等待访达 ⌃X 或 ⌘X", "Waiting for ⌃X or ⌘X in Finder")
  var finderCutStatus: String {
    guard FinderPasteBridge.enabled else { return ui("请在隐私与安全性 → 辅助功能中重新添加当前应用", "Re-add DeskFolder in Privacy & Security → Accessibility") }
    guard finderCut?.isReady == true else { return ui("未连接访达，请检查辅助功能授权并重新开关", "Check Accessibility access and re-enable Finder cut.") }
    return ui("已连接 · ", "Connected · ") + latestFinderCut
  }

  private func reportFinderCut(_ message: String) {
    latestFinderCut = message
    showFileMessage(message)
  }

  private func acceptFinderSelection(_ selection: [URL], generation: Int) {
    guard movingGeneration == nil, NSPasteboard.general.changeCount == generation else {
      reportFinderCut(ui("剪贴板或移动状态已变化，请重新剪切", "Clipboard or move changed. Cut again."))
      return
    }
    writeFileClipboard(selection, cut: true, finderGeneration: generation, origin: .finderShortcut)
    if cutOrigin == .finderShortcut && cutOrder == selection
      && cutGeneration == NSPasteboard.general.changeCount && cutGeneration != generation {
      reportFinderCut(ui("访达已剪切 ", "Finder cut: ") + String(selection.count) + ui(" 项 · 到目标位置按 ⌘V", " · Press ⌘V at the destination"))
    } else {
      reportFinderCut(ui("无法登记剪切，请检查文件权限或剪贴板", "Unable to cut. Check permissions and the clipboard."))
    }
  }

  func refreshFinderCut() {
    guard FinderPasteBridge.enabled else {
      finderCut = nil
      if cutOrigin == .finderShortcut { forgetCut() }
      return
    }
    finderCut?.cancelPendingCopyUnlessAtDestination()
    if let finderCut, finderCut.isReady, finderCut.matchesFinder { return }
    finderCut = FinderPasteBridge(cut: { [weak self] selection, generation in
      self?.acceptFinderSelection(selection, generation: generation)
    }, canCut: { [weak self] in
      guard let self else { return false }
      return self.movingGeneration == nil
    })
    finderCut?.report = { [weak self] message in self?.reportFinderCut(message) }
    finderCut?.canRoutePaste = { [weak self] in
      guard let self, self.finderPasteIntact, let generation = self.cutGeneration else { return false }
      return self.movingGeneration == nil && !self.cutOrder.isEmpty
        && NSPasteboard.general.changeCount == generation
    }
    finderCut?.validatePaste = { [weak self] in
      guard let self, let generation = self.cutGeneration else { return false }
      for (url, identity) in self.cutItemsByURL {
        guard CutIdentity(url) == identity else { return false }
      }
      return NSPasteboard.general.changeCount == generation
    }
    finderCut?.moveSent = { [weak self] in
      guard let self, let generation = self.cutGeneration else { return }
      let originals = self.cutItemsByURL
      self.followFinderMove(originals)
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
        guard let self else { return }
        self.checkCut()
        if self.cutGeneration == generation && self.cutItemsByURL == originals {
          self.reportFinderCut(ui("原文件仍在，请检查访达移动进度", "Originals remain. Check the move in Finder."))
        }
      }
    }
    finderCut?.copyStarted = { [weak self] in self?.forgetCut() }
  }
  // Finder may replace the pasteboard before committing a move. Retire cut status
  // immediately, but check source identities briefly even if FSEvents are delayed.
  private func followFinderMove(_ sources: [URL: CutIdentity], attempt: Int = 0) {
    let delays = [0.0, 0.25, 0.75, 1.5, 3.0, 6.0, 12.0]
    guard !sources.isEmpty, attempt < delays.count else { return }
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delays[attempt]) { [weak self] in
      let remaining = sources.filter { !$0.value.changed(at: $0.key) }
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        if remaining.count != sources.count {
          let displayed = self.searchField == nil ? self.urls : self.unfilteredURLs
          if displayed.contains(where: { sources[$0] != nil && remaining[$0] == nil }) {
            self.reload()
          }
        }
        self.followFinderMove(remaining, attempt: attempt + 1)
      }
    }
  }
  private func forgetCut() {
    finderPasteIntact = false
    cutOrigin = .desktop
    cutTimer?.invalidate()
    cutTimer = nil
    cutItemsByURL.removeAll()
    cutOrder = []
    cutSet = []
    cutGeneration = nil
    needsDisplay = true
  }
  private func activeCutGeneration() -> Int? {
    guard let generation = cutGeneration else { return nil }
    guard generation == NSPasteboard.general.changeCount else {
      if movingGeneration != generation { followFinderMove(cutItemsByURL) }
      forgetCut()
      return nil
    }
    return movingGeneration == generation ? nil : generation
  }

  private static func remainingCutItems(_ items: [URL], identities: [URL: CutIdentity]) -> [URL] {
    items.filter { url in
      guard let original = identities[url] else { return false }
      return !original.changed(at: url)
    }
  }

  private func checkCut() {
    guard activeCutGeneration() != nil else { return }
    updateCutItems(Self.remainingCutItems(cutOrder, identities: cutItemsByURL))
  }

  private func pollCut() {
    guard let generation = activeCutGeneration(), !cutScanInProgress else { return }
    let items = cutOrder
    let identities = cutItemsByURL
    cutScanInProgress = true
    DispatchQueue.global(qos: .utility).async { [weak self] in
      let remaining = Self.remainingCutItems(items, identities: identities)
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.cutScanInProgress = false
        guard remaining.count != items.count, self.activeCutGeneration() == generation,
          self.cutItemsByURL == identities else { return }
        self.updateCutItems(remaining)
      }
    }
  }

  private func updateCutItems(_ remaining: [URL]) {
    guard remaining.count != cutOrder.count else { return }
    if remaining.isEmpty {
      forgetCut()
    } else {
      finderPasteIntact = false
      cutOrder = remaining
      cutSet = Set(remaining)
      cutItemsByURL = cutItemsByURL.filter { cutSet.contains($0.key) }
    }
    reload()
  }
  private func writeFileClipboard(_ urls: [URL], cut: Bool, finderGeneration: Int? = nil,
    origin: CutOrigin = .desktop) {
    guard !urls.isEmpty else { return }
    var identities = [URL: CutIdentity]()
    if cut {
      for url in urls {
        guard let value = CutIdentity(url) else {
          showFileMessage(ui("无法确认原文件，请刷新后重试", "Source unavailable. Refresh and try again."))
          return
        }
        identities[url] = value
      }
    }
    let board = NSPasteboard.general
    if let finderGeneration, finderGeneration != board.changeCount { return }
    forgetCut()
    finderCut?.cancelPendingCopy()
    board.clearContents()
    guard board.writeObjects(urls as [NSURL]) else {
      showFileMessage(ui("无法写入剪贴板", "Cannot write to the clipboard"))
      return
    }
    guard cut else { return }
    cutOrigin = origin
    cutGeneration = board.changeCount
    cutItemsByURL = identities
    cutOrder = urls
    cutSet = Set(urls)
    finderPasteIntact = true
    refreshFinderCut()
    let timer = Timer(timeInterval: 0.45, repeats: true) { [weak self] _ in self?.pollCut() }
    timer.tolerance = 0.05
    cutTimer = timer
    RunLoop.main.add(timer, forMode: .common)
    needsDisplay = true
  }
  @objc private func cutItems() {
    let files = transferSelection
    guard !files.isEmpty else { return }
    writeFileClipboard(files, cut: true)
    if cutOrder == files {
      let hint = finderCut?.isReady != true ? ui("DeskFolder ⌘V · 访达 ⌥⌘V", "DeskFolder ⌘V · Finder ⌥⌘V") : ui("DeskFolder 或访达文件区 ⌘V", "⌘V in DeskFolder or Finder")
      showFileMessage(ui("已剪切 ", "Cut: ") + String(files.count) + ui(" 项 · ", " · ") + hint)
    }
  }
  @objc private func copyItems() { writeFileClipboard(transferSelection, cut: false) }
  @objc private func pasteItems() { pasteClipboard(forceMove: false) }
  @objc private func moveClipboard() { pasteClipboard(forceMove: true) }
  @objc private func moveToFolder() {
    checkCut()
    let sources = selection.isEmpty ? cutOrder : transferSelection
    guard !sources.isEmpty else {
      showFileMessage(ui("请先选择要移动的项目", "Select items to move"))
      return
    }
    let useCut = cutGeneration != nil && Set(sources) == cutSet
    let generation = cutGeneration
    var original = [URL: CutIdentity]()
    for source in sources {
      guard let id = CutIdentity(source), !useCut || cutItemsByURL[source] == id else {
        showFileMessage(ui("源项目发生变化，请重新选择", "Source changed. Select the items again."))
        return
      }
      original[source] = id
    }
    let panel = NSOpenPanel()
    panel.title = ui("移动到文件夹", "Move to Folder")
    panel.message = ui("为 ", "Choose a destination for ") + String(sources.count) + ui(" 个项目选择目标文件夹", " items")
    panel.prompt = ui("移动到此处", "Move Here")
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.canCreateDirectories = true
    NSApp.activate(ignoringOtherApps: true)
    guard panel.runModal() == .OK, let dest = panel.url else { return }
    guard sources.allSatisfy({ CutIdentity($0) == original[$0] }) else {
      showFileMessage(ui("源项目发生变化，已停止移动", "Source changed. Move stopped."))
      checkCut()
      return
    }
    if useCut {
      guard let g = generation, g == NSPasteboard.general.changeCount, g == cutGeneration,
        Set(sources) == cutSet
      else {
        checkCut()
        showFileMessage(ui("剪切状态已更改，请重新选择项目", "Cut changed. Select the items again."))
        return
      }
      pasteClipboard(forceMove: true, overrideDestination: dest)
      return
    }
    let target = dest.standardizedFileURL.resolvingSymlinksInPath()
    let pending = sources.filter {
      $0.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path
        != target.path
    }
    guard !pending.isEmpty else {
      showFileMessage(ui("项目已在此文件夹，未移动", "Items are already here."))
      return
    }
    let finish = feedback(ui("移动", "Move"), count: pending.count)
    ops.move(pending, to: dest) { [weak self] in
      finish()
      self?.checkCut()
    }
  }
  private func pasteClipboard(forceMove: Bool, overrideDestination: URL? = nil) {
    guard let root = folder else { return }
    checkCut()
    let board = NSPasteboard.general
    let generation = board.changeCount
    let internalCut = cutGeneration == generation
    if !internalCut && !forceMove && finderCut?.blocksDesktopPaste(generation: generation) == true {
      let currentSelection = selection
      if finderCut?.enqueueDesktopPaste(generation: generation, action: { [weak self] in
        guard let self, self.window?.isKeyWindow == true, self.folder == root,
          self.selection == currentSelection else { return }
        self.pasteClipboard(forceMove: false, overrideDestination: overrideDestination)
      }) != true {
        showFileMessage(ui("访达剪切尚未确认，请回访达重新剪切", "Cut not confirmed. Cut again in Finder."))
      }
      return
    }
    let incoming = internalCut ? cutOrder : files(board)
    guard !incoming.isEmpty, generation == board.changeCount else { return }
    let target = selection.count == 1 ? firstChosen.flatMap(directory) : nil
    let destination: URL
    if let explicit = overrideDestination {
      destination = explicit
    } else if let selected = target {
      let identity = CutIdentity(selected)
      let isSource = incoming.contains { u in
        u.standardizedFileURL.path == selected.standardizedFileURL.path
          || (identity != nil && CutIdentity(u) == identity)
      }
      destination = isSource ? selected.deletingLastPathComponent() : selected
    } else {
      destination = root
    }
    guard internalCut || forceMove else {
      let done = feedback(ui("复制", "Copy"), count: incoming.count)
      ops.paste(incoming, to: destination, moving: false) { _ in done() }
      return
    }
    guard generation != movingGeneration else {
      showFileMessage(ui("移动正在进行中", "Move in progress"))
      return
    }
    var ids = [URL: CutIdentity]()
    for source in incoming {
      guard let id = CutIdentity(source), !internalCut || cutItemsByURL[source] == id else {
        showFileMessage(ui("源项目有变化，请重新选择后剪切", "Source changed. Select and cut again."))
        return
      }
      ids[source] = id
    }
    let dest = destination.standardizedFileURL.resolvingSymlinksInPath()
    let siblings =
      overrideDestination == nil
      ? Set(incoming.filter { FileOperations.isSiblingFolder($0, in: dest) }) : []
    let actionable = incoming.filter {
      siblings.contains($0)
        || $0.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path
          != dest.path
    }
    guard !actionable.isEmpty else {
      showFileMessage(ui("项目已在此文件夹，未移动", "Items are already here."))
      return
    }
    guard board.changeCount == generation else {
      checkCut()
      return
    }
    movingGeneration = generation
    let action = siblings.isEmpty ? ui("移动", "Move") : siblings.count == actionable.count ? ui("创建副本", "Duplicate") : ui("粘贴", "Paste")
    let done = feedback(action, count: actionable.count)
    let finish: ([URL]) -> Void = { [weak self] completed in
      done()
      guard let self = self else { return }
      if self.movingGeneration == generation { self.movingGeneration = nil }
      guard board.changeCount == generation, !internalCut || self.cutGeneration == generation else {
        self.checkCut()
        return
      }
      let consumed = Set(completed.map { $0.standardizedFileURL.path })
      let remaining = incoming.filter { !consumed.contains($0.standardizedFileURL.path) }
      if remaining.isEmpty {
        self.forgetCut()
        board.clearContents()
      } else if remaining.count != incoming.count {
        guard remaining.allSatisfy({ CutIdentity($0) == ids[$0] }) else {
          self.checkCut()
          return
        }
        self.writeFileClipboard(remaining, cut: internalCut,
          finderGeneration: internalCut && self.cutOrigin != .desktop ? generation : nil,
          origin: self.cutOrigin)
        self.showFileMessage(ui("仍有 \(remaining.count) 项未处理", "Items remaining: \(remaining.count)"))
      }
    }
    if overrideDestination != nil {
      ops.move(actionable, to: destination) {
        finish(actionable.filter { CutIdentity($0) != ids[$0] })
      }
    } else {
      ops.paste(actionable, to: destination, moving: true, done: finish)
    }
  }
  @objc private func discard() {
    let entries = transferSelection
    if !entries.isEmpty { ops.trash(entries, done: feedback(ui("移到废纸篓", "Move to Trash"), count: entries.count)) }
  }
  @objc private func undoFiles() {
    guard ops.canUndo else { return }
    ops.undo { [weak self] in self?.reload() }
  }

  @objc private func batchRename() {
    let entries = transferSelection
    guard !entries.isEmpty, let names = BatchRenameDialog(entries).run() else { return }
    ops.batchRename(entries, names: names) { [weak self] in self?.reload() }
  }

  @objc private func groupSelection() {
    let entries = transferSelection
    guard let root = folder, !entries.isEmpty else { return }
    let prompt = NSAlert()
    prompt.messageText = ui("用所选的 \(entries.count) 个项目新建文件夹", "New Folder with \(entries.count) Items")
    prompt.informativeText = ui("项目将移入“\(root.lastPathComponent)”中的新文件夹。", "Items will move into a new folder in “\(root.lastPathComponent)”.")
    let field = FileNameField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
    field.stringValue = ui("未命名文件夹", "untitled folder")
    prompt.accessoryView = field
    prompt.addButton(withTitle: ui("新建并移动", "Create and Move"))
    prompt.addButton(withTitle: ui("取消", "Cancel"))
    prompt.window.initialFirstResponder = field
    guard prompt.runModal() == .alertFirstButtonReturn else { return }
    ops.group(entries, in: root, name: field.stringValue) { [weak self] result in
      guard let self, self.folder == root else { return }
      self.reload()
      guard let result else { return }
      self.endSearch()
      guard let item = self.urls.first(where: { $0.path == result.path }) else { return }
      self.selection = [item]
      self.keyboardItem = item
      self.anchor = item
      self.showItem(item)
    }
  }

  @objc private func newFolder() {
    endSearch()
    guard let root = folder else { return }
    for i in 1...9999 {
      let u = root.appendingPathComponent(i == 1 ? ui("未命名文件夹", "untitled folder") : ui("未命名文件夹 \(i)", "untitled folder \(i)"), isDirectory: true)
      do {
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: false)
        reload()
        if let item = urls.first(where: { $0.path == u.path }) {
          selection = [item]
          keyboardItem = item
          anchor = item
          showItem(item)
        }
        return
      } catch CocoaError.fileWriteFileExists { continue } catch {
        NSApp.presentError(error)
        return
      }
    }
  }
  @objc private func reset() {
    sortIndex = 0
    descending = true
    sortBy(0)
  }
  private func resize(_ by: CGFloat) {
    size = max(40, min(94, size + by))
    saveLayout()
    selection = []
    arrange()
  }
  @objc private func larger() { resize(8) }
  @objc private func smaller() { resize(-8) }
  @objc private func toggleSearch() {
    if searchField == nil { beginSearch() } else { endSearch() }
  }
  func toggleDesktopSearch() {
    focus()
    toggleSearch()
  }
  var allowsSearchKeyboardInput: Bool {
    guard editor == nil, let window else { return false }
    let responder = window.firstResponder
    if responder == nil || responder === window || responder === self { return true }
    guard let searchEditor = searchField?.currentEditor(), responder === searchEditor
    else { return false }
    return (searchEditor as? NSTextView)?.hasMarkedText() != true
  }
  var searchShortcut: DesktopVisibilityShortcut? = .defaultSearch

  private func handleSearchKey(_ event: NSEvent) -> Bool {
    guard searchShortcut?.matches(event) == true, allowsSearchKeyboardInput else { return false }
    if !event.isARepeat { toggleSearch() }
    return true
  }

  private func handleFileCutKey(_ e: NSEvent) -> Bool {
    let modifiers = e.modifierFlags.intersection([.command, .control, .option, .shift, .function])
    guard window?.firstResponder === self, modifiers == .control || modifiers == .command,
      e.keyCode == 7 || e.charactersIgnoringModifiers?.lowercased() == "x"
    else { return false }
    if !e.isARepeat { cutItems() }
    return true
  }
  override func performKeyEquivalent(with e: NSEvent) -> Bool {
    cancelPendingRename()
    if handleSearchKey(e) || handleFileCutKey(e) { return true }
    if e.modifierFlags.contains(.command), let text = searchField?.currentEditor(),
      window?.firstResponder === text {
      switch e.charactersIgnoringModifiers?.lowercased() {
      case "a": text.selectAll(nil)
      case "x": text.cut(nil)
      case "c": text.copy(nil)
      case "v": text.paste(nil)
      default: return super.performKeyEquivalent(with: e)
      }
      return true
    }
    guard e.modifierFlags.contains(.command), window?.firstResponder === self else {
      return super.performKeyEquivalent(with: e)
    }
    if e.keyCode == 9 && e.modifierFlags.contains(.option) {
      moveClipboard()
      return true
    }
    if e.keyCode == 8 && e.modifierFlags.contains(.option) {
      copyPaths()
      return true
    }
    if e.keyCode == 125 {
      openItems()
      return true
    }
    if e.keyCode == 126 {
      upDirectory()
      return true
    }
    if e.keyCode == 0 || e.charactersIgnoringModifiers?.lowercased() == "a" {
      let modifiers = e.modifierFlags.intersection([.command, .control, .option, .shift, .function])
      if modifiers == .command {
        selectCurrentPage()
        return true
      }
      if !isListMode && modifiers == [.command, .option] {
        selectAllResults()
        return true
      }
    }
    switch e.charactersIgnoringModifiers?.lowercased() {
    case "1": if isListMode { toggleListMode() }
    case "2": if !isListMode { toggleListMode() }
    case "c": if e.modifierFlags.contains(.option) { copyPaths() } else { copyItems() }
    case "x" where e.modifierFlags.contains(.shift): moveToFolder()
    case "v": if e.modifierFlags.contains(.option) { moveClipboard() } else { pasteItems() }
    case "o": openItems()
    case "r": reload()
    case "n" where e.modifierFlags.contains(.control): groupSelection()
    case "n" where e.modifierFlags.contains(.shift): newFolder()
    case "z" where !e.modifierFlags.contains(.shift) && ops.canUndo: undoFiles()
    default: if e.keyCode == 51 { discard() } else { return super.performKeyEquivalent(with: e) }
    }
    return true
  }
  override func keyDown(with e: NSEvent) {
    cancelPendingRename()
    if handleSearchKey(e) || handleFileCutKey(e) { return }
    switch e.keyCode {
    case 36, 76, 120:
      if selection.count > 1 { batchRename() } else { renameItem() }
    case 49:
      if !e.isARepeat { toggleQuickLook() }
    case 53:
      if panelGesture != nil { cancelPanelGesture(); return }
      if searchField != nil { endSearch(); return }
      checkCut()
      if cutGeneration != nil {
        forgetCut()
        showFileMessage(ui("已取消剪切标记", "Cut canceled"))
      } else {
        selection = []
        needsDisplay = true
      }
    case 123, 124, 125, 126: navigate(e)
    case 116, 121:
      let step = e.keyCode == 116 ? -1 : 1
      if isListMode {
        scrollY += CGFloat(step) * listContent.height
      } else {
        page = min(pages - 1, max(0, page + step))
      }
      arrange()
    default: super.keyDown(with: e)
    }
  }
}
