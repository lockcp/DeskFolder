import AppKit

final class CanvasFiles: NSObject {
    private enum Operation: String {
        case move, copy, trash, rename
        static let moveQueue = DispatchQueue(label: "CanvasFiles.move", qos: .userInitiated)
        static let copyQueue = DispatchQueue(label: "CanvasFiles.copy", qos: .userInitiated)
        static let trashQueue = DispatchQueue(label: "CanvasFiles.trash", qos: .userInitiated)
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
        panel.messageText = "文件操作未完成"
        panel.informativeText = text
        panel.addButton(withTitle: "好")
        panel.runModal()
    }

    private static func trashFailed(_ message: String) {
        NotificationCenter.default.post(name: Notification.Name(rawValue: "CanvasTrashFailed"),
                                        object: nil, userInfo: ["message": message])
    }

    private func reserve(_ operation: Operation, _ urls: [URL], done: () -> Void) -> Set<String>? {
        let keys = Set(urls.map { ($0.path as NSString).standardizingPath.precomposedStringWithCanonicalMapping.lowercased() })
        guard !keys.contains(where: { key in
            Self.reserved.contains { $0 == key || $0.hasPrefix(key + "/") || key.hasPrefix($0 + "/") }
        }) else {
            Self.logEvent(operation.rawValue + " busy")
            done()
            if operation == .trash { Self.trashFailed("项目正在处理中，请稍后再试。") }
            else { alert("所选项目正在处理中，请等待当前操作完成。") }
            return nil
        }
        Self.reserved.formUnion(keys)
        return keys
    }

    private func perform(_ operation: Operation, _ urls: [URL], done: @escaping () -> Void,
                         report: (([URL]) -> Void)? = nil,
                         action: @escaping (URL) throws -> Void) {
        guard let keys = reserve(operation, urls, done: done) else { return }
        let label = operation.rawValue
        operation.queue.async {
            Self.logEvent(label + " start count=\(keys.count)")
            var failures: [String] = []
            var completed: [URL] = []
            var seen = Set<URL>()
            for url in urls where seen.insert(url.standardizedFileURL).inserted {
                do {
                    guard url.isFileURL, url.standardizedFileURL.path != "/" else {
                        throw FileError("请选择本地文件或文件夹。")
                    }
                    Self.logEvent(label + " item begin")
                    try action(url)
                    completed.append(url)
                    Self.logEvent(label + " item success")
                } catch {
                    Self.logEvent(label + " error", error)
                    failures.append("\(url.lastPathComponent)  \(error.localizedDescription)")
                }
            }
            let summary = failures.prefix(6).joined(separator: "\n")
                + (failures.count > 6 ? "\n另有 \(failures.count - 6) 项失败。" : "")
            let failureCount = failures.count
            let successes = completed
            Self.logEvent(label + " finished failures=\(failures.count)")
            DispatchQueue.main.async {
                Self.reserved.subtract(keys)
                report?(successes)
                done()
                Self.logEvent(label + " callback returned")
                if operation == .trash && failureCount > 0 {
                    Self.trashFailed("有 \(failureCount) 项未能确认移入废纸篓，请检查原位置。")
                } else if !summary.isEmpty { self.alert(summary) }
            }
        }
    }

    private static func exists(_ item: URL) -> Bool {
        var value = stat()
        return lstat(item.path, &value) == 0
    }

    private static func same(_ a: URL, _ b: URL) -> Bool {
        var left = stat(), right = stat()
        guard stat(a.path, &left) == 0, stat(b.path, &right) == 0 else {
            return a.standardizedFileURL.path == b.standardizedFileURL.path
        }
        return left.st_dev == right.st_dev && left.st_ino == right.st_ino
    }

    private static func checkedFolder(for source: URL, in folder: URL) throws -> URL {
        let root = folder.standardizedFileURL.resolvingSymlinksInPath()
        guard folder.isFileURL, try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw FileError("目标文件夹不可用。")
        }
        var ancestor = root.path as NSString
        for _ in 0...ancestor.pathComponents.count {
            if same(source, URL(fileURLWithPath: ancestor as String, isDirectory: true)) {
                throw FileError("目标不能是文件夹自身或其子目录。")
            }
            if ancestor == "/" { break }
            let next = ancestor.deletingLastPathComponent as NSString
            guard next.length < ancestor.length else { throw FileError("目标路径异常。") }
            ancestor = next
        }
        guard ancestor == "/" else { throw FileError("无法确认目标路径。") }
        return root
    }

    private static func logEvent(_ action: String, _ error: Error? = nil) {
        var cause = error.map { $0 as NSError }
        var codes: [String] = []
        for _ in 0..<6 {
            guard let current = cause else { break }
            let domain = current.domain.range(of: "^[a-zA-Z0-9._-]{1,100}$", options: .regularExpression) != nil
                ? current.domain : "Other"
            codes.append("\(domain):\(current.code)")
            cause = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/DeskCanvasDrop.log")
        let fd = Darwin.open(file.path, O_WRONLY | O_NOFOLLOW | O_NONBLOCK | O_APPEND | O_CREAT, 0o600)
        guard fd >= 0 else { return }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink == 1, info.st_uid == getuid(), info.st_size < 131072 else { return }
        let line = ISO8601DateFormatter().string(from: Date()) + " " + action + " " + codes.joined(separator: " <- ") + "\n"
        try? handle.write(contentsOf: Data(line.utf8))
    }

    static func isSiblingFolder(_ source: URL, in folder: URL) -> Bool {
        var item = stat()
        return source.isFileURL && folder.isFileURL && lstat(source.path, &item) == 0
            && item.st_mode & S_IFMT == S_IFDIR && same(source.deletingLastPathComponent(), folder)
    }

    private static func transfer(_ source: URL, to folder: URL, moving requestedMove: Bool,
                                 pasting: Bool = false) throws {
        let root = try checkedFolder(for: source, in: folder)
        let sibling = same(source.deletingLastPathComponent(), root)
        var item = stat(), parent = stat()
        guard lstat(source.path, &item) == 0, stat(root.path, &parent) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        let duplicate = pasting && sibling && item.st_mode & S_IFMT == S_IFDIR
        let moving = requestedMove && !duplicate
        if moving && sibling { return }
        let name = source.lastPathComponent + (duplicate ? "_副本" : "")
        let ext = item.st_mode & S_IFMT == S_IFDIR ? "" : (name as NSString).pathExtension
        let stem = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        let suffix = ext.isEmpty ? "" : "." + ext
        for index in 0...10000 {
            let candidate = index == 0 ? name : stem + "-\(index)" + suffix
            let target = root.appendingPathComponent(candidate, isDirectory: false)
            if exists(target) { continue }
            if moving && item.st_dev == parent.st_dev {
                if renamex_np(source.path, target.path, UInt32(RENAME_EXCL)) == 0 { return }
                let code = errno
                if code == EEXIST { continue }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
            }
            do {
                if moving { try FileManager.default.moveItem(at: source, to: target) }
                else { try FileManager.default.copyItem(at: source, to: target) }
                return
            } catch let error as NSError {
                guard error.domain == NSCocoaErrorDomain, error.code == NSFileWriteFileExistsError,
                      exists(target), exists(source) else { throw error }
            }
        }
        throw FileError("同名项目过多，请换一个名称。")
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
              sources.allSatisfy({ !Self.same($0.deletingLastPathComponent(), folder) }) else { return false }
        guard let keys = reserve(.move, sources, done: {}) else { return false }
        defer { Self.reserved.subtract(keys) }
        var failures: [String] = []
        for source in sources {
            do {
                try Self.transfer(source, to: folder, moving: true)
                guard !Self.exists(source) else { throw FileError("项目仍在原位置。") }
            } catch {
                Self.logEvent("external drop move", error)
                failures.append("\(source.lastPathComponent)  \(error.localizedDescription)")
            }
        }
        if !failures.isEmpty {
            let message = failures.prefix(6).joined(separator: "\n")
            DispatchQueue.main.async { self.alert(message) }
        }
        return failures.isEmpty
    }

    func move(_ urls: [URL], to folder: URL, done: @escaping () -> Void) {
        perform(.move, urls, done: done) { try Self.transfer($0, to: folder, moving: true) }
    }

    func copy(_ urls: [URL], to folder: URL, done: @escaping () -> Void) {
        perform(.copy, urls, done: done) { try Self.transfer($0, to: folder, moving: false) }
    }

    func rename(_ url: URL, to name: String, done: @escaping () -> Void) {
        guard name != url.lastPathComponent else { done(); return }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name != ".", name != "..", !name.contains("/"), !name.contains(":"),
              !name.contains("\0") else {
            alert("请输入有效的文件名。")
            done()
            return
        }
        perform(.rename, [url], done: done) { source in
            let target = source.deletingLastPathComponent().appendingPathComponent(name)
            // On case-insensitive APFS the existing spelling resolves to the same
            // entry. Let the filesystem decide atomically instead of preflighting.
            guard renamex_np(source.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
                let code = errno
                if code == EEXIST { throw FileError("目标位置已有同名项目。") }
                if code == ENAMETOOLONG { throw FileError("文件名过长，请缩短后重试。") }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
            }
        }
    }

    func trash(_ urls: [URL], done: @escaping () -> Void) {
        guard let first = urls.first else { done(); return }
        let panel = NSAlert()
        panel.messageText = urls.count == 1 ? "将“\(first.lastPathComponent)”移到废纸篓？" :
            "将所选的 \(urls.count) 个项目移到废纸篓？"
        panel.informativeText = "同步目录中的移除会同步到云端和其他设备。系统废纸篓不可用时，原项目会保留。"
        panel.addButton(withTitle: "移到废纸篓")
        panel.addButton(withTitle: "取消")
        guard panel.runModal() == .alertFirstButtonReturn else { done(); return }
        perform(.trash, urls, done: done) { item in
            try FileManager.default.trashItem(at: item, resultingItemURL: nil)
            var info = stat()
            guard lstat(item.path, &info) != 0 else {
                throw FileError("原位置仍有同名项目。")
            }
            guard errno == ENOENT else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        }
    }

    func preview(_ urls: [URL]) {
        let items = urls.filter { $0.isFileURL }
        guard !items.isEmpty else { return }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/qlmanage")
        task.arguments = ["-p"] + items.map { $0.path }
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { alert(error.localizedDescription) }
    }
}
