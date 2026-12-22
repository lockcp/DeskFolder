import AppKit

enum Interface {
  static let languageKey = "DeskFolderLanguage"
  static let appearanceKey = "DeskFolderAppearance"

  static var usesEnglish: Bool {
    switch UserDefaults.standard.string(forKey: languageKey) {
    case "zh": return false
    case "en": return true
    default: return Locale.preferredLanguages.first?.hasPrefix("zh") != true
    }
  }

  static func applyAppearance() {
    switch UserDefaults.standard.string(forKey: appearanceKey) {
    case "light": NSApp.appearance = NSAppearance(named: .aqua)
    case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
    default: NSApp.appearance = nil
    }
  }
}

func ui(_ chinese: String, _ english: String) -> String {
  Interface.usesEnglish ? english : chinese
}

extension NSView {
  var lightSurface: Bool {
    effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua
  }
  var surfaceInk: NSColor { lightSurface ? .black : .white }
  var surfacePaper: NSColor { lightSurface ? .white : .black }
}

// Only an explicit request may briefly show the list while the pointer is outside.
struct HoverGate {
  private var blockedAt: NSPoint?
  private var manualDeadline: TimeInterval?

  mutating func requestShow(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
    manualDeadline = now + 2.5
    blockedAt = nil
  }

  mutating func cancelRequest() { manualDeadline = nil }

  mutating func visible(inside: Bool, permitted: Bool, dragging: Bool, holding: Bool, point: NSPoint,
    now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
    let manual = manualDeadline.map { now < $0 } ?? false
    // Geometry alone ends the grace period. Focus and window metadata can arrive late.
    if inside || !manual { manualDeadline = nil }
    if !inside {
      blockedAt = nil
      return holding || manual
    }
    if manual || holding || dragging { return true }
    guard permitted else {
      blockedAt = point
      return false
    }
    // A stationary pointer must not reopen the list just because focus changed.
    // Moving out from under a covering window is enough, even within the list.
    if let blockedAt, hypot(point.x - blockedAt.x, point.y - blockedAt.y) < 2 { return false }
    blockedAt = nil
    return true
  }

  static func holding(visible: Bool, modal: Bool, preview: Bool, menu: Bool,
    leftDown: Bool, tracking: Bool, receiving: Bool) -> Bool {
    visible && (modal || preview || menu || (leftDown && (tracking || receiving)))
  }
}
