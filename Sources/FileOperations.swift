import AppKit

final class FileOperations: NSObject {
  private enum Operation {
    case move, copy, trash, rename
    static let moveQueue = DispatchQueue(label: "FileOperations.move", qos: .userInitiated)
    static let copyQueue = DispatchQueue(label: "FileOperations.copy", qos: .userInitiated)
    static let trashQueue = DispatchQueue(label: "FileOperations.trash", qos: .userInitiated)
    var queue: DispatchQueue {
      switch self {
      case .move, .rename: return Self.moveQueue
      case .copy: return Self.copyQueue
      case .trash: return Self.trashQueue
      }
    }
  }
  // Reservations are established and released on the main thread.
  private static var reserved = Set<String>()

  private struct FileError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
  }

  private func alert(_ text: String) {
    let panel = NSAlert()
    panel.messageText = ui("文件操作未完成", "File Operation Incomplete")
    panel.informativeText = text
    panel.addButton(withTitle: ui("好", "OK"))
    panel.runModal()
  }

  private static func trashFailed(_ message: String) {
    NotificationCenter.default.post(
      name: Notification.Name(rawValue: "CanvasTrashFailed"),
      object: nil, userInfo: ["message": message])
  }

  private func reserve(_ operation: Operation, _ urls: [URL], done: () -> Void) -> Set<String>? {
    let keys = Set(
      urls.map {
        ($0.path as NSString).standardizingPath.precomposedStringWithCanonicalMapping.lowercased()
      })
    guard
      !keys.contains(where: { key in
        Self.reserved.contains { $0 == key || $0.hasPrefix(key + "/") || key.hasPrefix($0 + "/") }
      })
    else {
      done()
      if operation == .trash {
        Self.trashFailed(ui("项目正在处理中，请稍后再试。", "Items are busy. Try again later."))
      } else {
        alert(ui("所选项目正在处理中，请等待当前操作完成。", "Wait for the current operation to finish."))
      }
      return nil
    }
    Self.reserved.formUnion(keys)
    return keys
  }

  private struct Identity: Equatable {
    let device: dev_t
    let inode: ino_t
    let birth: time_t
    let nanos: Int

    init(_ url: URL, following: Bool = false) throws {
      var value = stat()
      guard (following ? stat(url.path, &value) : lstat(url.path, &value)) == 0 else {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
      }
      device = value.st_dev
      inode = value.st_ino
      birth = value.st_birthtimespec.tv_sec
      nanos = value.st_birthtimespec.tv_nsec
    }
  }

  private struct Change {
    let original: URL
    let parent: Identity
    let current: URL
    let item: Identity
  }

  private struct GroupFolder {
    let url: URL
    let identity: Identity
  }

  private struct Entry {
    let changes: [Change]
    let group: GroupFolder?
  }

  private var history: [Entry] = []
  private var undoing = false
  var canUndo: Bool { !history.isEmpty && !undoing }

  private func remember(_ changes: [Change], group: GroupFolder? = nil) {
    guard !changes.isEmpty else { return }
    history.append(Entry(changes: changes, group: group))
    if history.count > 30 { history.removeFirst() }
  }

  private static func record(_ source: URL, action: (URL) throws -> URL?) throws -> Change? {
    let parent = try Identity(source.deletingLastPathComponent(), following: true)
    let before = try Identity(source)
    guard let target = try action(source) else { return nil }
    let after = try Identity(target)
    guard before.device != after.device || before == after else {
      throw FileError(ui("目标项目已变化，无法安全记录撤销。", "The destination changed. Undo could not be recorded safely."))
    }
    return Change(original: source, parent: parent, current: target, item: after)
  }

  private static func restore(_ change: Change) throws {
    let parent = change.original.deletingLastPathComponent()
    guard try Identity(change.current) == change.item,
      try Identity(parent, following: true) == change.parent else {
      throw FileError(ui("项目或原文件夹已被替换，已跳过。", "Skipped an item because it or its original folder was replaced."))
    }
    _ = try checkedFolder(for: change.current, in: parent)
    if change.item.device == change.parent.device {
      try exclusiveRename(change.current, to: change.original)
    } else {
      guard !exists(change.original) else { throw FileError(ui("原位置已有同名项目。", "A name is already in use at the original location.")) }
      try FileManager.default.moveItem(at: change.current, to: change.original)
    }
  }

  // Never remove a folder recursively. It may have gained other files since grouping.
  private static func removeEmptyGroup(_ group: GroupFolder) throws {
    guard try Identity(group.url) == group.identity else { return }
    if rmdir(group.url.path) != 0 && errno != ENOTEMPTY && errno != EEXIST {
      throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
  }

  func undo(done: @escaping () -> Void) {
    guard canUndo, let entry = history.last else { done(); return }
    let paths = entry.changes.flatMap { [$0.original, $0.current] } + [entry.group?.url].compactMap { $0 }
    guard let keys = reserve(.move, paths, done: done) else { return }
    history.removeLast()
    undoing = true
    Operation.moveQueue.async {
      var remaining = [Change]()
      var failures = [String]()
      for change in entry.changes.reversed() {
        do { try Self.restore(change) }
        catch {
          remaining.append(change)
          failures.append("\(change.current.lastPathComponent)  \(error.localizedDescription)")
        }
      }
      if remaining.isEmpty, let group = entry.group {
        do { try Self.removeEmptyGroup(group) }
        catch { failures.append(error.localizedDescription) }
      }
      let retry = Array(remaining.reversed())
      let message = Self.summary(failures)
      DispatchQueue.main.async {
        Self.reserved.subtract(keys)
        self.undoing = false
        self.remember(retry, group: entry.group)
        done()
        if !message.isEmpty { self.alert(message) }
      }
    }
  }

  private static func summary(_ failures: [String]) -> String {
    failures.prefix(6).joined(separator: "\n")
      + (failures.count > 6 ? ui("\n另有 \(failures.count - 6) 项失败。", "\nAdditional failures: \(failures.count - 6).") : "")
  }

  private func perform(
    _ operation: Operation, _ urls: [URL], done: @escaping () -> Void,
    report: (([URL]) -> Void)? = nil,
    didMoveAll: (() -> Void)? = nil,
    destinations: [URL] = [], prepare: @escaping () throws -> GroupFolder? = { nil },
    action: @escaping (URL) throws -> URL?
  ) {
    guard let keys = reserve(operation, urls + destinations, done: done) else { return }
    operation.queue.async {
      var failures: [String] = []
      var completed: [URL] = []
      var changes = [Change]()
      let group: GroupFolder?
      do { group = try prepare() }
      catch {
        let message = error.localizedDescription
        DispatchQueue.main.async {
          Self.reserved.subtract(keys)
          done()
          self.alert(message)
        }
        return
      }
      var seen = Set<URL>()
      for url in urls where seen.insert(url.standardizedFileURL).inserted {
        do {
          guard url.isFileURL, url.standardizedFileURL.path != "/" else {
            throw FileError(ui("请选择本地文件或文件夹。", "Choose local files or folders."))
          }
          if operation == .move || operation == .rename {
            if let change = try Self.record(url, action: action) { changes.append(change) }
          } else {
            _ = try action(url)
          }
          completed.append(url)
        } catch {
          failures.append("\(url.lastPathComponent)  \(error.localizedDescription)")
        }
      }
      if changes.isEmpty, let group {
        do { try Self.removeEmptyGroup(group) }
        catch { failures.append(error.localizedDescription) }
      }
      let recorded = changes
      let summary = Self.summary(failures)
      let failureCount = failures.count
      let successes = completed
      DispatchQueue.main.async {
        Self.reserved.subtract(keys)
        self.remember(recorded, group: group)
        report?(successes)
        if failureCount == 0, !recorded.isEmpty, recorded.count == urls.count { didMoveAll?() }
        done()
        if operation == .trash && failureCount > 0 {
          Self.trashFailed(ui("有 \(failureCount) 项未能确认移入废纸篓，请检查原位置。", "Check the original location. Unconfirmed moves to Trash: \(failureCount)."))
        } else if !summary.isEmpty {
          self.alert(summary)
        }
      }
    }
  }

  private static func exists(_ item: URL) -> Bool {
    var value = stat()
    return lstat(item.path, &value) == 0
  }

  private static func same(_ a: URL, _ b: URL) -> Bool {
    var left = stat()
    var right = stat()
    guard stat(a.path, &left) == 0, stat(b.path, &right) == 0 else {
      return a.standardizedFileURL.path == b.standardizedFileURL.path
    }
    return left.st_dev == right.st_dev && left.st_ino == right.st_ino
  }

  private static func checkedFolder(for source: URL, in folder: URL) throws -> URL {
    let root = folder.standardizedFileURL.resolvingSymlinksInPath()
    guard folder.isFileURL, try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
    else {
      throw FileError(ui("目标文件夹不可用。", "Destination folder unavailable."))
    }
    var info = stat()
    guard lstat(source.path, &info) == 0 else {
      throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
    // Links are transferred as links, even when they point to an ancestor.
    guard info.st_mode & S_IFMT == S_IFDIR else { return root }
    var ancestor = root.path as NSString
    for _ in 0...ancestor.pathComponents.count {
      if same(source, URL(fileURLWithPath: ancestor as String, isDirectory: true)) {
        throw FileError(ui("目标不能是文件夹自身或其子目录。", "A folder cannot be placed inside itself or its descendants."))
      }
      if ancestor == "/" { break }
      let next = ancestor.deletingLastPathComponent as NSString
      guard next.length < ancestor.length else { throw FileError(ui("目标路径异常。", "Invalid destination path.")) }
      ancestor = next
    }
    guard ancestor == "/" else { throw FileError(ui("无法确认目标路径。", "Could not verify the destination.")) }
    return root
  }

  static func isSiblingFolder(_ source: URL, in folder: URL) -> Bool {
    var item = stat()
    return source.isFileURL && folder.isFileURL && lstat(source.path, &item) == 0
      && item.st_mode & S_IFMT == S_IFDIR && same(source.deletingLastPathComponent(), folder)
  }

  private static func transfer(
    _ source: URL, to folder: URL, moving requestedMove: Bool,
    pasting: Bool = false
  ) throws -> URL? {
    let root = try checkedFolder(for: source, in: folder)
    let sibling = same(source.deletingLastPathComponent(), root)
    var item = stat()
    var parent = stat()
    guard lstat(source.path, &item) == 0, stat(root.path, &parent) == 0 else {
      throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
    let duplicate = pasting && sibling && item.st_mode & S_IFMT == S_IFDIR
    let moving = requestedMove && !duplicate
    if moving && sibling { return nil }
    let name = source.lastPathComponent + (duplicate ? ui("_副本", "_copy") : "")
    let ext = item.st_mode & S_IFMT == S_IFDIR ? "" : (name as NSString).pathExtension
    let stem = ext.isEmpty ? name : (name as NSString).deletingPathExtension
    let suffix = ext.isEmpty ? "" : "." + ext
    for index in 0...10000 {
      let candidate = index == 0 ? name : stem + "-\(index)" + suffix
      let target = root.appendingPathComponent(candidate, isDirectory: false)
      if exists(target) { continue }
      if moving && item.st_dev == parent.st_dev {
        if renamex_np(source.path, target.path, UInt32(RENAME_EXCL)) == 0 { return target }
        let code = errno
        if code == EEXIST { continue }
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
      }
      do {
        if moving {
          try FileManager.default.moveItem(at: source, to: target)
        } else {
          try FileManager.default.copyItem(at: source, to: target)
        }
        return moving ? target : nil
      } catch let error as NSError {
        guard error.domain == NSCocoaErrorDomain, error.code == NSFileWriteFileExistsError,
          exists(target), exists(source)
        else { throw error }
      }
    }
    throw FileError(ui("同名项目过多，请换一个名称。", "Too many name conflicts. Choose another name."))
  }

  func paste(_ urls: [URL], to folder: URL, moving: Bool, done: @escaping ([URL]) -> Void) {
    var successes = [URL]()
    perform(moving ? .move : .copy, urls, done: { done(successes) }, report: { successes = $0 }) {
      try Self.transfer($0, to: folder, moving: moving, pasting: true)
    }
  }

  // AppKit reports the completed operation to the drag source as soon as this returns.
  func moveExternalDrop(_ urls: [URL], to folder: URL) -> Bool {
    let sources = Array(Set(urls.map { $0.standardizedFileURL }))
    guard !sources.isEmpty, sources.allSatisfy({ $0.isFileURL && $0.path != "/" }),
      sources.allSatisfy({ !Self.same($0.deletingLastPathComponent(), folder) })
    else { return false }
    guard let keys = reserve(.move, sources, done: {}) else { return false }
    defer { Self.reserved.subtract(keys) }
    var failures: [String] = []
    var changes = [Change]()
    for source in sources {
      do {
        if let change = try Self.record(source, action: { try Self.transfer($0, to: folder, moving: true) }) {
          changes.append(change)
        }
        guard !Self.exists(source) else { throw FileError(ui("项目仍在原位置。", "The item remains at its original location.")) }
      } catch {
        failures.append("\(source.lastPathComponent)  \(error.localizedDescription)")
      }
    }
    remember(changes)
    if !failures.isEmpty {
      let message = Self.summary(failures)
      DispatchQueue.main.async { self.alert(message) }
    }
    return failures.isEmpty
  }

  func move(_ urls: [URL], to folder: URL, didMoveAll: (() -> Void)? = nil, done: @escaping () -> Void) {
    perform(.move, urls, done: done, didMoveAll: didMoveAll) {
      try Self.transfer($0, to: folder, moving: true)
    }
  }

  func copy(_ urls: [URL], to folder: URL, didCopyAll: (() -> Void)? = nil, done: @escaping () -> Void) {
    perform(.copy, urls, done: done, report: { successes in
      if !successes.isEmpty, successes.count == Set(urls.map(\.standardizedFileURL)).count {
        didCopyAll?()
      }
    }) { try Self.transfer($0, to: folder, moving: false) }
  }

  static func copyImportedFile(_ file: URL, to folder: URL) throws {
    let ext = file.pathExtension
    try publish(in: folder, stem: file.deletingPathExtension().lastPathComponent,
      suffix: ext.isEmpty ? "" : "." + ext) {
      try FileManager.default.copyItem(at: file, to: $0)
    }
  }

  static func writeImportedImage(_ data: Data, name: String, typeExtension: String, to folder: URL) throws {
    let cleaned = name.unicodeScalars.filter { $0 != "/" && $0 != ":" && !CharacterSet.controlCharacters.contains($0) }
    let stem = String(String.UnicodeScalarView(cleaned)).trimmingCharacters(in: .whitespacesAndNewlines)
    let safeName = stem.isEmpty || stem.hasPrefix(".") ? ui("浏览器图像", "Browser Image") : String(stem.prefix(55))
    try publish(in: folder, stem: safeName, suffix: "." + typeExtension) {
      try data.write(to: $0)
    }
  }

  // Build privately on the destination volume, then publish without replacing any entry.
  private static func publish(
    in folder: URL, stem: String, suffix: String,
    build: (URL) throws -> Void
  ) throws {
    let staging = folder.appendingPathComponent(
      ".DeskFolder-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(
      at: staging, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: staging) }
    let output = staging.appendingPathComponent("output" + suffix, isDirectory: false)
    try build(output)
    for index in 0...10000 {
      let name = stem + (index == 0 ? "" : "-\(index)") + suffix
      let target = folder.appendingPathComponent(name, isDirectory: false)
      if renamex_np(output.path, target.path, UInt32(RENAME_EXCL)) == 0 { return }
      let code = errno
      guard code == EEXIST else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }
    }
    throw FileError(ui("同名项目过多，请换一个名称。", "Too many name conflicts. Choose another name."))
  }

  private static func duplicateItem(_ item: URL) throws {
    var info = stat()
    guard lstat(item.path, &info) == 0 else {
      throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
    let directory = info.st_mode & S_IFMT == S_IFDIR
    let package =
      directory && (try? item.resourceValues(forKeys: [.isPackageKey]).isPackage) == true
    let ext = directory && !package ? "" : item.pathExtension
    let stem = ext.isEmpty ? item.lastPathComponent : item.deletingPathExtension().lastPathComponent
    try publish(
      in: item.deletingLastPathComponent(), stem: stem + ui("_副本", "_copy"),
      suffix: ext.isEmpty ? "" : "." + ext
    ) { output in
      try FileManager.default.copyItem(at: item, to: output)
    }
  }

  func duplicate(_ urls: [URL], done: @escaping () -> Void) {
    perform(.copy, urls, done: done) { try Self.duplicateItem($0); return nil }
  }

  private static func archive(_ items: [URL], in folder: URL) throws {
    guard let first = items.first, folder.isFileURL else { throw FileError(ui("请选择本地项目。", "Choose local items.")) }
    let sources = items.map(\.standardizedFileURL)
    guard sources.allSatisfy({ $0.isFileURL && $0.path != "/" && exists($0) }) else {
      throw FileError(ui("部分所选项目已无法读取，请刷新后重试。", "Some items are unreadable. Refresh and try again."))
    }
    var sharedPath = sources[0].deletingLastPathComponent().pathComponents
    for item in sources.dropFirst() {
      let components = item.deletingLastPathComponent().pathComponents
      sharedPath = zip(sharedPath, components).prefix { $0.0 == $0.1 }.map { $0.0 }
    }
    let parent = URL(fileURLWithPath: NSString.path(withComponents: sharedPath), isDirectory: true)
    let root = try checkedFolder(for: sources[0], in: folder)
    for item in sources.dropFirst() { _ = try checkedFolder(for: item, in: root) }
    let relativeNames = sources.map { item in
      "./" + item.pathComponents.dropFirst(sharedPath.count).joined(separator: "/")
    }
    let stem = items.count == 1 ? first.lastPathComponent : ui("归档", "Archive")
    try publish(in: root, stem: stem, suffix: ".zip") { output in
      let task = Process()
      task.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
      task.currentDirectoryURL = parent
      // Preserve links, include package contents, and treat every name literally.
      task.arguments =
        ["-q", "-r", "-y", "-MM", "-nw", output.path, "--"]
        + relativeNames
      task.environment = ["LANG": "en_US.UTF-8"]
      task.standardInput = FileHandle.nullDevice
      task.standardOutput = FileHandle.nullDevice
      task.standardError = FileHandle.nullDevice
      try task.run()
      task.waitUntilExit()
      guard task.terminationReason == .exit, task.terminationStatus == 0 else {
        throw FileError(ui("压缩失败（zip \(task.terminationStatus)），请检查读取权限和可用空间。", "Compression failed (zip \(task.terminationStatus)). Check read access and available space."))
      }
    }
  }

  func compress(_ urls: [URL], to folder: URL, done: @escaping () -> Void) {
    guard !urls.isEmpty else {
      done()
      return
    }
    guard let keys = reserve(.copy, urls, done: done) else { return }
    Operation.copyQueue.async {
      let failure: String?
      do {
        try Self.archive(urls, in: folder)
        failure = nil
      } catch {
        failure = error.localizedDescription
      }
      DispatchQueue.main.async {
        Self.reserved.subtract(keys)
        done()
        if let failure = failure { self.alert(failure) }
      }
    }
  }

  private static func validName(_ name: String) -> Bool {
    !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
      name != "." && name != ".." && !name.contains("/") && !name.contains(":") &&
      !name.contains("\0")
  }

  private static func exclusiveRename(_ source: URL, to target: URL) throws {
    guard renamex_np(source.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
      let code = errno
      if code == EEXIST { throw FileError(ui("目标位置已有同名项目。", "An item with this name already exists at the destination.")) }
      if code == ENAMETOOLONG { throw FileError(ui("文件名过长，请缩短后重试。", "Shorten the file name and try again.")) }
      throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
    }
  }

  func rename(_ url: URL, to name: String, done: @escaping () -> Void) {
    batchRename([url], names: [name], done: done)
  }

  func batchRename(_ urls: [URL], names: [String], done: @escaping () -> Void) {
    guard urls.count == names.count, names.allSatisfy(Self.validName),
      Set(urls).count == urls.count else {
      done()
      alert(ui("请输入有效的文件名。", "Enter a valid file name."))
      return
    }
    let targets = zip(urls, names).map { $0.deletingLastPathComponent().appendingPathComponent($1, isDirectory: false) }
    let plan = Dictionary(uniqueKeysWithValues: zip(urls, targets))
    let inputs = urls.filter { plan[$0]?.lastPathComponent != $0.lastPathComponent }
    guard !inputs.isEmpty else { done(); return }
    perform(.rename, inputs, done: done, destinations: targets, prepare: {
      guard Set(targets.map { $0.path }).count == targets.count else {
        throw FileError(ui("批量改名后的名称有重复。", "The new names contain duplicates."))
      }
      for source in inputs {
        guard let target = plan[source] else { continue }
        if Self.exists(target), try Identity(source) != Identity(target) {
          throw FileError(ui("目标位置已有“\(target.lastPathComponent)”，未执行改名。", "“\(target.lastPathComponent)” already exists. No rename performed."))
        }
      }
      return nil
    }) { source in
      guard let target = plan[source] else { return nil }
      try Self.exclusiveRename(source, to: target)
      return target
    }
  }

  func group(_ urls: [URL], in folder: URL, name: String, done: @escaping (URL?) -> Void) {
    guard !urls.isEmpty, folder.isFileURL, Self.validName(name) else {
      done(nil)
      alert(ui("请选择项目并输入有效的文件夹名称。", "Select items and enter a valid folder name."))
      return
    }
    let target = folder.appendingPathComponent(name, isDirectory: true)
    var result: URL?
    perform(.move, urls, done: { done(result) },
      report: { if !$0.isEmpty { result = target } }, destinations: [target], prepare: {
        for url in urls { _ = try Self.checkedFolder(for: url, in: folder) }
        guard mkdir(target.path, 0o755) == 0 else {
          if errno == EEXIST { throw FileError(ui("目标位置已有同名项目。", "An item with this name already exists at the destination.")) }
          throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return try GroupFolder(url: target, identity: Identity(target))
      }) { source in
        try Self.transfer(source, to: target, moving: true)
      }
  }

  func trash(_ urls: [URL], done: @escaping () -> Void) {
    guard let first = urls.first else { done(); return }
    // A sync provider can replace an item while the confirmation dialog is open.
    Operation.trashQueue.async {
      let identities = urls.reduce(into: [URL: Identity]()) { $0[$1] = try? Identity($1) }
      DispatchQueue.main.async {
        self.confirmTrash(urls, first: first, identities: identities, done: done)
      }
    }
  }

  private func confirmTrash(_ urls: [URL], first: URL, identities: [URL: Identity],
    done: @escaping () -> Void) {
    let panel = NSAlert()
    panel.messageText =
      urls.count == 1 ? ui("将“\(first.lastPathComponent)”移到废纸篓？", "Move “\(first.lastPathComponent)” to the Trash?") : ui("将所选的 \(urls.count) 个项目移到废纸篓？", "Move \(urls.count) selected items to the Trash?")
    panel.informativeText = ui("同步目录中的移除会同步到云端和其他设备。系统废纸篓不可用时，原项目会保留。", "Removing synced items also affects the cloud and other devices. Originals are kept if the Trash is unavailable.")
    panel.addButton(withTitle: ui("移到废纸篓", "Move to Trash"))
    panel.addButton(withTitle: ui("取消", "Cancel"))
    guard panel.runModal() == .alertFirstButtonReturn else {
      done()
      return
    }
    perform(.trash, urls, done: done) { item in
      guard let original = identities[item], try Identity(item) == original else {
        throw FileError(ui("项目已变化，已跳过。", "The item changed and was skipped."))
      }
      try FileManager.default.trashItem(at: item, resultingItemURL: nil)
      var info = stat()
      guard lstat(item.path, &info) != 0 else {
        throw FileError(ui("原位置仍有同名项目。", "An item with this name remains at the original location."))
      }
      guard errno == ENOENT else {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
      }
      return nil
    }
  }

  func previewWithSystemTool(_ urls: [URL]) {
    let items = urls.filter { $0.isFileURL }
    guard !items.isEmpty else { return }
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/qlmanage")
    task.arguments = ["-p"] + items.map(\.path)
    task.standardOutput = FileHandle.nullDevice
    task.standardError = FileHandle.nullDevice
    task.terminationHandler = { [weak self] process in
      if process.terminationReason == .exit && process.terminationStatus != 0 {
        DispatchQueue.main.async { [weak self] in self?.alert(ui("系统未能打开快速查看。", "Could not open Quick Look.")) }
      }
    }
    do { try task.run() } catch { alert(error.localizedDescription) }
  }

}
