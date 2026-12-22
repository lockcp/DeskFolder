import AppKit

struct RenameRule {
  enum Mode: Int, CaseIterable {
    case replace, prefix, suffix, number
    var title: String {
      switch self {
      case .replace: return ui("替换文字", "Replace Text")
      case .prefix: return ui("添加前缀", "Add Prefix")
      case .suffix: return ui("添加后缀", "Add Suffix")
      case .number: return ui("按顺序编号", "Number Items")
      }
    }
  }

  let mode: Mode
  let text: String
  let extra: String

  func name(for url: URL, index: Int) -> String {
    let ext = url.hasDirectoryPath ? "" : url.pathExtension
    let stem = ext.isEmpty ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
    let result: String
    switch mode {
    case .replace:
      result = text.isEmpty ? stem : stem.replacingOccurrences(of: text, with: extra)
    case .prefix: result = text + stem
    case .suffix: result = stem + text
    case .number:
      guard let first = Int(extra), (0...999999999).contains(first) else { return "" }
      result = (text.isEmpty ? stem + "-" : text) + String(format: "%03ld", first + index)
    }
    guard !result.isEmpty else { return "" }
    return ext.isEmpty ? result : result + "." + ext
  }

  func highlights(for url: URL, renamed name: String) -> (removed: [NSRange], added: [NSRange]) {
    guard name != url.lastPathComponent, !name.isEmpty else { return ([], []) }
    let ext = url.hasDirectoryPath ? "" : url.pathExtension
    let stem = ext.isEmpty ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
    let oldLength = stem.utf16.count
    let newLength = name.utf16.count - (ext.isEmpty ? 0 : ext.utf16.count + 1)
    switch mode {
    case .prefix:
      return ([], [NSRange(location: 0, length: text.utf16.count)])
    case .suffix:
      return ([], [NSRange(location: oldLength, length: text.utf16.count)])
    case .number:
      if text.isEmpty {
        return ([], [NSRange(location: oldLength, length: newLength - oldLength)])
      }
      return ([NSRange(location: 0, length: oldLength)], [NSRange(location: 0, length: newLength)])
    case .replace:
      guard !text.isEmpty else { return ([], []) }
      var removed = [NSRange]()
      var added = [NSRange]()
      var cursor = stem.startIndex
      var offset = 0
      while cursor < stem.endIndex, let match = stem.range(of: text, range: cursor..<stem.endIndex) {
        let range = NSRange(match, in: stem)
        removed.append(range)
        if !extra.isEmpty {
          added.append(NSRange(location: range.location + offset, length: extra.utf16.count))
        }
        offset += extra.utf16.count - range.length
        cursor = match.upperBound
      }
      return (removed, added)
    }
  }
}

// Accessory apps have no Edit menu to dispatch shortcuts to the active field editor.
@MainActor final class FileNameField: NSTextField {
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
    guard flags.contains(.command), let editor = currentEditor() as? NSTextView,
      window?.firstResponder === editor else { return super.performKeyEquivalent(with: event) }
    switch (flags, event.charactersIgnoringModifiers?.lowercased()) {
    case (.command, "a"): editor.selectAll(nil)
    case (.command, "x"): editor.cut(nil)
    case (.command, "c"): editor.copy(nil)
    case (.command, "v"): editor.pasteAsPlainText(nil)
    case (.command, "z"): editor.undoManager?.undo()
    case ([.command, .shift], "z"): editor.undoManager?.redo()
    default: return super.performKeyEquivalent(with: event)
    }
    return true
  }
}

@MainActor final class BatchRenameDialog: NSObject, NSTextFieldDelegate {
  private let urls: [URL]
  private let alert = NSAlert()
  private let mode = NSPopUpButton(frame: NSRect(x: 0, y: 342, width: 140, height: 28))
  private let text = FileNameField(frame: NSRect(x: 146, y: 344, width: 182, height: 24))
  private let extra = FileNameField(frame: NSRect(x: 336, y: 344, width: 174, height: 24))
  private let preview = NSTextView()
  private let status = NSTextField(labelWithString: "")
  private var names = [String]()

  init(_ urls: [URL]) {
    self.urls = urls
    super.init()
    alert.messageText = ui("批量重命名 · \(urls.count) 项", "Batch Rename · \(urls.count)")
    alert.addButton(withTitle: ui("重命名", "Rename"))
    alert.addButton(withTitle: ui("取消", "Cancel"))
    let view = NSView(frame: NSRect(x: 0, y: 0, width: 510, height: 374))
    mode.addItems(withTitles: RenameRule.Mode.allCases.map(\.title))
    mode.target = self
    mode.action = #selector(changeMode)
    text.delegate = self
    extra.delegate = self
    status.frame = NSRect(x: 0, y: 0, width: 510, height: 22)
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 28, width: 510, height: 304))
    scroll.hasVerticalScroller = true
    scroll.borderType = .bezelBorder
    preview.frame = NSRect(origin: .zero, size: scroll.contentSize)
    preview.autoresizingMask = [.width]
    preview.isEditable = false
    preview.isHorizontallyResizable = false
    preview.textContainer?.lineBreakMode = .byCharWrapping
    preview.isVerticallyResizable = true
    preview.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    preview.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
    preview.textContainer?.widthTracksTextView = true
    preview.font = .systemFont(ofSize: 13)
    preview.textContainerInset = NSSize(width: 6, height: 6)
    scroll.documentView = preview
    for control in [mode, text, extra, scroll, status] as [NSView] { view.addSubview(control) }
    alert.accessoryView = view
    alert.window.initialFirstResponder = text
    changeMode()
  }

  private var operation: RenameRule.Mode { RenameRule.Mode(rawValue: mode.indexOfSelectedItem) ?? .replace }

  @objc private func changeMode() {
    text.placeholderString = operation == .number ? ui("名称前缀（可留空）", "Name prefix (optional)") : (operation == .replace ? ui("查找文字", "Find") : ui("输入文字", "Enter text"))
    extra.placeholderString = operation == .number ? ui("起始编号", "Start at") : ui("替换为（可留空）", "Replace with (optional)")
    extra.stringValue = operation == .number ? "1" : ""
    extra.isHidden = operation == .prefix || operation == .suffix
    update()
  }

  func controlTextDidChange(_ notification: Notification) { update() }

  private func previewLine(_ name: String, original: Bool, ranges: [NSRange], error: String? = nil)
    -> NSAttributedString
  {
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byCharWrapping
    paragraph.headIndent = 44
    paragraph.tabStops = [NSTextTab(textAlignment: .left, location: paragraph.headIndent)]
    paragraph.paragraphSpacing = original ? 3 : 15
    paragraph.lineSpacing = 2
    let label = original ? ui("原名\t", "Old\t") : ui("新名\t", "New\t")
    let line = NSMutableAttributedString(string: label, attributes: [
      .font: NSFont.systemFont(ofSize: 12, weight: .medium),
      .foregroundColor: NSColor.secondaryLabelColor,
    ])
    let start = line.length
    line.append(NSAttributedString(string: name, attributes: [
      .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor,
    ]))
    let tint: NSColor = original ? .systemRed : .systemGreen
    for range in ranges where range.length > 0 && NSMaxRange(range) <= line.length - start {
      line.addAttributes([
        .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
        .backgroundColor: tint.withAlphaComponent(0.22),
      ], range: NSRange(location: start + range.location, length: range.length))
    }
    if let error {
      line.append(NSAttributedString(string: "  ⚠︎ " + error, attributes: [
        .foregroundColor: NSColor.systemRed, .font: NSFont.systemFont(ofSize: 12, weight: .medium),
      ]))
    }
    line.append(NSAttributedString(string: "\n"))
    line.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: line.length))
    return line
  }

  private func update() {
    let rule = RenameRule(mode: operation, text: text.stringValue, extra: extra.stringValue)
    names = urls.enumerated().map { rule.name(for: $0.element, index: $0.offset) }
    var seen = Set<String>()
    var invalid = false
    var changes = 0
    let lines = NSMutableAttributedString(string: "")
    for (url, name) in zip(urls, names) {
      let path = url.deletingLastPathComponent().appendingPathComponent(name).path
      let conflict = !seen.insert(path.precomposedStringWithCanonicalMapping.lowercased()).inserted
      let bad = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        || name == "." || name == ".." || name.contains("/") || name.contains(":")
        || name.contains("\0") || name.utf8.count > 255 || conflict
      if url.lastPathComponent != name { changes += 1 }
      invalid = invalid || bad
      let highlights = rule.highlights(for: url, renamed: name)
      let error: String?
      if name.isEmpty && operation == .number { error = ui("请输入 0 至 999999999 的起始编号", "Enter a starting number from 0 to 999999999") }
      else if name.isEmpty { error = ui("名称不能为空", "Name required") }
      else if conflict { error = ui("目标名称重复", "Duplicate name") }
      else if name.utf8.count > 255 { error = ui("名称过长", "Name too long") }
      else { error = bad ? ui("名称无效", "Invalid name") : nil }
      lines.append(previewLine(url.lastPathComponent, original: true, ranges: highlights.removed))
      lines.append(previewLine(name, original: false, ranges: highlights.added, error: error))
    }
    preview.textStorage?.setAttributedString(lines)
    status.stringValue = invalid ? ui("请检查编号、名称或同名冲突", "Check numbers, names, and conflicts") : ui("将更改 \(changes) 项，文件扩展名会保留", "Items to rename: \(changes). Extensions will be preserved.")
    alert.buttons.first?.isEnabled = !invalid && changes > 0
  }

  func run() -> [String]? { alert.runModal() == .alertFirstButtonReturn ? names : nil }
}
