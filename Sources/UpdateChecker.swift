import AppKit

// Compare release numbers, never internal build numbers. Normalize v1.2 and 1.2.0.
struct ReleaseVersion: Comparable {
  let major: Int
  let minor: Int
  let patch: Int

  init?(_ text: String) {
    let number = text.first == "v" || text.first == "V" ? text.dropFirst() : text[...]
    let parts = number.split(separator: ".", omittingEmptySubsequences: false)
    guard (2...3).contains(parts.count) else { return nil }
    let values = parts.compactMap { part -> Int? in
      guard part.count == 1 || part.first != "0",
        part.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
      return Int(part)
    }
    guard values.count == parts.count else { return nil }
    major = values[0]
    minor = values[1]
    patch = values.count == 3 ? values[2] : 0
  }

  static func < (a: Self, b: Self) -> Bool {
    (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch)
  }

  var normalized: String { "\(major).\(minor).\(patch)" }
}

struct PublishedUpdate {
  let version: ReleaseVersion
  let notes: String
  let page: URL
}

enum FeedError: Error { case noRelease, invalidRelease, noInstaller, network }

private struct GitHubRelease: Decodable {
  struct Asset: Decodable {
    let name: String
    let browser_download_url: String
    let state: String
    let size: Int
  }
  let tag_name: String
  let draft: Bool
  let prerelease: Bool
  let body: String?
  let assets: [Asset]
}

final class ReleaseFeed: NSObject, URLSessionTaskDelegate {
  static let endpoint = URL(string: "https://api.github.com/repos/lockcp/DeskFolder/releases/latest")!
  private static let releases = "https://github.com/lockcp/DeskFolder/releases"
  private static let maxBytes = 512 * 1024

  func urlSession(_ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void) {
    completionHandler(nil)
  }

  static func latest(current: String) async throws -> PublishedUpdate? {
    let config = URLSessionConfiguration.ephemeral
    config.httpCookieStorage = nil
    config.httpShouldSetCookies = false
    config.urlCredentialStorage = nil
    config.urlCache = nil
    config.timeoutIntervalForRequest = 12
    config.timeoutIntervalForResource = 20
    let session = URLSession(configuration: config, delegate: ReleaseFeed(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    var request = URLRequest(url: endpoint)
    request.setValue("DeskFolder", forHTTPHeaderField: "User-Agent")
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    let (stream, response) = try await session.bytes(for: request)
    guard let http = response as? HTTPURLResponse, http.url == endpoint else { throw FeedError.network }
    if http.statusCode == 404 { throw FeedError.noRelease }
    guard http.statusCode == 200, http.expectedContentLength <= maxBytes else { throw FeedError.network }
    var data = Data(capacity: max(0, Int(http.expectedContentLength)))
    for try await byte in stream {
      guard data.count < maxBytes else { throw FeedError.invalidRelease }
      data.append(byte)
    }
    try Task.checkCancellation()
    return try parse(data, current: current)
  }

  static func parse(_ data: Data, current: String) throws -> PublishedUpdate? {
    guard data.count <= maxBytes, let release = try? JSONDecoder().decode(GitHubRelease.self, from: data),
      let installed = ReleaseVersion(current), let version = ReleaseVersion(release.tag_name)
    else { throw FeedError.invalidRelease }
    guard !release.draft, !release.prerelease else { throw FeedError.noRelease }
    guard version > installed else { return nil }
    let tag = release.tag_name
    guard release.assets.contains(where: { asset in
      let name = asset.name
      return asset.state == "uploaded" && asset.size > 0 && name.hasPrefix("DeskFolder-")
        && name.hasSuffix(".dmg")
        && ReleaseVersion(String(name.dropFirst("DeskFolder-".count).dropLast(4))) == version
        && asset.browser_download_url == "\(releases)/download/\(tag)/\(name)"
    }), let page = URL(string: "\(releases)/tag/\(tag)") else { throw FeedError.noInstaller }
    // Only render short, plain text. Links from the response are never opened.
    let raw = (release.body ?? "").unicodeScalars.prefix(1200)
    let text = String(String.UnicodeScalarView(raw.filter { scalar in
      scalar == "\n" || (!CharacterSet.controlCharacters.contains(scalar)
        && scalar.properties.generalCategory != .format)
    }))
    let notes = text.split(whereSeparator: \.isNewline).prefix(8)
      .map { String($0.prefix(100)) }.joined(separator: "\n")
    return PublishedUpdate(version: version, notes: notes, page: page)
  }
}

final class UpdateChecker {
  private let defaults = UserDefaults.standard
  private let enabledKey = "DeskFolderAutomaticUpdateChecks"
  private let lastCheckKey = "DeskFolderLastUpdateCheck"
  private let availableKey = "DeskFolderAvailableUpdate"
  private let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
  private var timer: Timer?
  private var job: Task<Void, Never>?
  private var manual = false
  var checkingManually: Bool { job != nil && manual }

  var menuTitle: String {
    if checkingManually { return ui("正在检查更新…", "Checking for Updates…") }
    if let value = defaults.string(forKey: availableKey), let latest = ReleaseVersion(value),
      let installed = ReleaseVersion(current), latest > installed {
      return ui("发现新版本 \(latest.normalized)…", "Update Available · \(latest.normalized)…")
    }
    return ui("检查更新…", "Check for Updates…")
  }

  var automatic: Bool {
    get { defaults.object(forKey: enabledKey) as? Bool ?? true }
    set {
      defaults.set(newValue, forKey: enabledKey)
      if !newValue && !manual { stop() }
      schedule()
    }
  }

  static func delay(since lastCheck: Date?, now: Date) -> TimeInterval {
    let day: TimeInterval = 86_400
    guard let lastCheck, lastCheck <= now else { return 30 }
    return max(30, day - now.timeIntervalSince(lastCheck))
  }

  func schedule() {
    timer?.invalidate()
    timer = nil
    guard automatic else { return }
    let delay = Self.delay(since: defaults.object(forKey: lastCheckKey) as? Date, now: Date())
    timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] fired in
      guard let self, self.timer === fired, self.automatic else { return }
      self.check(manual: false)
    }
  }

  func check(manual requested: Bool) {
    manual = manual || requested
    guard job == nil else { return }
    defaults.set(Date(), forKey: lastCheckKey)
    schedule()
    job = Task { @MainActor [weak self, current] in
      let result: Result<PublishedUpdate?, Error>
      do { result = .success(try await ReleaseFeed.latest(current: current)) }
      catch { result = .failure(error) }
      guard !Task.isCancelled, let self else { return }
      let explicit = self.manual
      self.job = nil
      self.manual = false
      // A background check only changes the menu. Never interrupt a drag or steal focus.
      if case .success(let update) = result {
        self.defaults.set(update?.version.normalized, forKey: self.availableKey)
      } else if case .failure(let error as FeedError) = result, error != .network {
        self.defaults.removeObject(forKey: self.availableKey)
      }
      if explicit { self.present(result) }
    }
  }

  func stop() {
    timer?.invalidate()
    timer = nil
    job?.cancel()
    job = nil
    manual = false
  }

  private func present(_ result: Result<PublishedUpdate?, Error>) {
    let alert = NSAlert()
    var page: URL?
    switch result {
    case .success(let update?):
      let number = update.version.normalized
      alert.messageText = ui("可更新到 DeskFolder \(number)", "DeskFolder \(number) is available")
      let summary = ui("当前版本 \(current)。请在 GitHub 下载并手动安装。", "You have \(current). Download and install the update from GitHub.")
      alert.informativeText = update.notes.isEmpty ? summary : summary + "\n\n" + update.notes
      alert.addButton(withTitle: ui("查看发布页", "View Release"))
      alert.addButton(withTitle: ui("稍后", "Later"))
      page = update.page
    case .success(nil):
      alert.messageText = ui("已是最新版本", "You’re up to date")
      alert.informativeText = "DeskFolder " + current
    case .failure(let error):
      alert.messageText = ui("无法检查更新", "Unable to Check for Updates")
      switch error {
      case FeedError.noRelease:
        alert.informativeText = ui("暂未找到正式发布版本。", "No official release was found.")
      case FeedError.invalidRelease, FeedError.noInstaller:
        alert.informativeText = ui("无法确认版本或对应的 DMG 安装包，请稍后重试。", "The release or matching DMG could not be verified. Try again later.")
      default:
        alert.informativeText = ui("暂时无法连接 GitHub，请检查网络或稍后重试。", "GitHub is unavailable. Check your connection or try again later.")
      }
    }
    if page == nil { alert.addButton(withTitle: ui("好", "OK")) }
    NSApp.activate(ignoringOtherApps: true)
    if alert.runModal() == .alertFirstButtonReturn, let page { NSWorkspace.shared.open(page) }
  }
}
