import AppKit
import Darwin
import ImageIO
import UniformTypeIdentifiers

enum BrowserDrop {
  typealias TypeID = NSPasteboard.PasteboardType
  static let legacyFiles = TypeID("NSFilenamesPboardType")
  private static let promises = NSFilePromiseReceiver.readableDraggedTypes.map { TypeID($0) }
  private static let images = [UTType.png, .jpeg, .gif, .webP, .tiff].map { TypeID($0.identifier) }
  static let types = [.fileURL, legacyFiles] + promises + images

  enum Content {
    case files, browser, unsupported

    func operation(_ mask: NSDragOperation, preferCopy: Bool = false) -> NSDragOperation {
      if case .unsupported = self { return [] }
      if case .files = self, !preferCopy, mask.contains(.move) { return .move }
      return mask.contains(.copy) ? .copy : []
    }
  }

  static func localFile(_ url: URL) -> Bool {
    url.isFileURL && (url.host?.isEmpty != false || url.host?.lowercased() == "localhost")
      && url.user == nil && url.password == nil && url.port == nil && url.query == nil
      && url.fragment == nil && url.path.hasPrefix("/") && !url.absoluteString.contains("%00")
      && url.standardizedFileURL.path != "/"
  }

  // Only accept explicit file representations. Text and website URLs are not file grants.
  static func inspect(_ board: NSPasteboard) -> Content {
    if board.availableType(from: [.fileURL, legacyFiles]) != nil { return .files }
    return board.availableType(from: promises + images) == nil ? .unsupported : .browser
  }

  static func directFiles(_ board: NSPasteboard) -> [URL] {
    if let items = board.pasteboardItems, items.contains(where: { $0.types.contains(.fileURL) }) {
      let files = items.compactMap { item -> URL? in
        guard let text = item.string(forType: .fileURL), let url = URL(string: text),
          localFile(url) else { return nil }
        return url
      }
      return files.count == items.count ? files : []
    }
    guard let names = board.propertyList(forType: legacyFiles) as? [String],
      names.allSatisfy({ $0.hasPrefix("/") && !$0.contains("\0") }) else { return [] }
    let files = names.map { URL(fileURLWithPath: $0) }
    return files.allSatisfy(localFile) ? files : []
  }

  private static let queue: OperationQueue = {
    let queue = OperationQueue()
    queue.name = "DeskFolder.browserImports"
    queue.maxConcurrentOperationCount = 1
    return queue
  }()

  static func receive(_ board: NSPasteboard, to destination: URL,
    completion: @escaping (Bool) -> Void) throws -> Bool {
    let target = try Destination(destination)
    let receivers = board.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil)?
      .compactMap { $0 as? NSFilePromiseReceiver } ?? []
    if !receivers.isEmpty {
      // AppKit requires every receiver in this drag to share one destination.
      let staging = try DropStaging()
      for receiver in receivers {
        receiver.receivePromisedFiles(atDestination: staging.folder, options: [:], operationQueue: queue) {
          url, error in
          do {
            if let error { throw error }
            try staging.withFile(url) { try FileOperations.copyImportedFile($0, to: target.checked()) }
            DispatchQueue.main.async { completion(true) }
          } catch {
            DispatchQueue.main.async { completion(false) }
          }
        }
      }
      return true
    }

    // Snapshot bytes before the drag ends. Never derive a filename from a potentially private URL.
    let payloads = (board.pasteboardItems ?? []).compactMap { item -> Data? in
      guard let type = item.availableType(from: images) else { return nil }
      return item.data(forType: type)
    }
    guard !payloads.isEmpty else { return false }
    queue.addOperation {
      for data in payloads {
        do {
          let ext = try imageExtension(data)
          try FileOperations.writeImportedImage(data, name: ui("浏览器图像", "Browser Image"), typeExtension: ext, to: target.checked())
          DispatchQueue.main.async { completion(true) }
        } catch {
          DispatchQueue.main.async { completion(false) }
        }
      }
    }
    return true
  }

  static func imageExtension(_ data: Data) throws -> String {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      CGImageSourceGetCount(source) > 0, CGImageSourceGetStatus(source) == .statusComplete,
      let type = CGImageSourceGetType(source) as String?, images.contains(TypeID(type)),
      let ext = UTType(type)?.preferredFilenameExtension
    else { throw CocoaError(.fileReadCorruptFile) }
    return ext
  }

  private struct Destination {
    let path: URL
    let device: dev_t
    let inode: ino_t
    init(_ folder: URL) throws {
      path = folder.resolvingSymlinksInPath()
      var info = stat()
      guard lstat(path.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR
      else { throw CocoaError(.fileNoSuchFile) }
      device = info.st_dev
      inode = info.st_ino
    }
    func checked() throws -> URL {
      let current = try Destination(path)
      guard current.device == device, current.inode == inode else { throw CocoaError(.fileNoSuchFile) }
      return current.path
    }
  }
}

// The provider controls the callback URL. Pin a regular file under a private second
// name before copying, so replacing the delivered pathname cannot redirect the copy.
final class DropStaging {
  let folder: URL
  private let directory: FileHandle
  init() throws {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
    folder = root.appendingPathComponent("DeskFolder-Drop-" + UUID().uuidString, isDirectory: true)
    guard mkdir(folder.path, 0o700) == 0 else { throw CocoaError(.fileWriteUnknown) }
    let fd = open(folder.path, O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { rmdir(folder.path); throw CocoaError(.fileReadUnknown) }
    directory = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
  }

  deinit {
    var original = stat(), now = stat()
    if fstat(directory.fileDescriptor, &original) == 0, lstat(folder.path, &now) == 0,
      original.st_dev == now.st_dev, original.st_ino == now.st_ino {
      try? FileManager.default.removeItem(at: folder)
    }
  }

  func withFile(_ url: URL, copy: (URL) throws -> Void) throws {
    let name = url.lastPathComponent
    let fd = directory.fileDescriptor
    var info = stat()
    guard BrowserDrop.localFile(url), !name.isEmpty, !name.hasPrefix("."), !name.contains("/"),
      url.deletingLastPathComponent().path == folder.path,
      fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFREG,
      info.st_uid == geteuid(), info.st_nlink == 1
    else { throw CocoaError(.fileReadInvalidFileName) }
    let pin = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    guard mkdir(pin.path, 0o700) == 0 else { throw CocoaError(.fileWriteUnknown) }
    defer { try? FileManager.default.removeItem(at: pin) }
    let file = pin.appendingPathComponent(name, isDirectory: false)
    var pinned = stat()
    guard linkat(fd, name, AT_FDCWD, file.path, 0) == 0, lstat(file.path, &pinned) == 0,
      pinned.st_dev == info.st_dev, pinned.st_ino == info.st_ino, pinned.st_nlink == 2
    else { throw CocoaError(.fileReadInvalidFileName) }
    try copy(file)
  }
}
