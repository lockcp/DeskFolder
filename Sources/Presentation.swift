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

// An app switch while the pointer is inside must not act like a new mouse entry.
struct HoverGate {
  private var waitForExit = false

  mutating func visible(inside: Bool, permitted: Bool, manual: Bool, dragging: Bool,
    holding: Bool) -> Bool {
    if !inside || manual { waitForExit = false }
    else if !permitted { waitForExit = true }
    return manual || dragging || holding || (inside && permitted && !waitForExit)
  }
}
