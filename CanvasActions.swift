import AppKit

extension CanvasView {
    static let serviceTypes: [NSPasteboard.PasteboardType] = [
        .fileURL, NSPasteboard.PasteboardType("NSFilenamesPboardType")
    ]

    func writeServiceSelection(_ urls: [URL], to pasteboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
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

    func appendThirdPartyActions(to menu: NSMenu, urls: [URL]) -> NSMenuItem? {
        guard !urls.isEmpty else { return nil }
        menu.addItem(.separator())
        if NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.jinghaoshe.qspace.pro") != nil {
            let item = menu.addItem(withTitle: "用 QSpace Pro 打开", action: #selector(openInQSpace(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = urls
        }
        guard let services = NSApp.servicesMenu else { return nil }
        let item = menu.addItem(withTitle: "系统服务", action: nil, keyEquivalent: "")
        item.submenu = services
        return item
    }

    @objc private func openInQSpace(_ sender: NSMenuItem) {
        guard let selection = sender.representedObject as? [URL],
              let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.jinghaoshe.qspace.pro") else { return }
        let directories = selection.map { url -> URL in
            (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                ? url : url.deletingLastPathComponent()
        }
        var seen = Set<URL>()
        NSWorkspace.shared.open(directories.filter { seen.insert($0).inserted }, withApplicationAt: app,
                                configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error { DispatchQueue.main.async { NSApp.presentError(error) } }
        }
    }
}
