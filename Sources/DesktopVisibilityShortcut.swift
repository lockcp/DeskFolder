import AppKit
import Carbon

struct DesktopVisibilityShortcut: Codable, Equatable {
  let key: UInt16
  let modifiers: UInt32
  let keyLabel: String

  static let defaultSearch = Self(key: 3, modifiers: UInt32(cmdKey), keyLabel: "F")

  private init(key: UInt16, modifiers: UInt32, keyLabel: String) {
    self.key = key
    self.modifiers = modifiers
    self.keyLabel = keyLabel
  }

  var isValid: Bool {
    let allowed = UInt32(controlKey | optionKey | shiftKey | cmdKey)
    let required = UInt32(controlKey | optionKey | cmdKey)
    return key <= 127 && !keyLabel.isEmpty && keyLabel.count <= 4
      && modifiers & ~allowed == 0 && modifiers & required != 0
  }

  var label: String {
    let symbols = [
      (controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘"),
    ]
    return symbols.compactMap { modifiers & UInt32($0.0) != 0 ? $0.1 : nil }.joined() + keyLabel
  }

  func conflicts(with other: Self?) -> Bool {
    guard let other, other.modifiers == modifiers else { return false }
    return other.key == key || other.keyLabel.caseInsensitiveCompare(keyLabel) == .orderedSame
  }

  var conflictsWithDesktopCommand: Bool {
    if modifiers == UInt32(controlKey) { return key == 7 || keyLabel == "X" }
    guard modifiers & UInt32(cmdKey) != 0 else { return false }
    if [51, 117, 125, 126].contains(key) { return true }
    return ["A", "C", "M", "O", "Q", "R", "V", "W", "X", "Z", "1", "2", ","].contains(keyLabel)
      || (keyLabel == "N" && modifiers & UInt32(shiftKey | controlKey) != 0)
  }

  func matches(_ event: NSEvent) -> Bool {
    guard let pressed = Self(event: event) else { return false }
    return conflicts(with: pressed)
  }

  func configureMenuItem(_ item: NSMenuItem) {
    var flags: NSEvent.ModifierFlags = []
    if modifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
    if modifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
    if modifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
    if modifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
    let mappedKeys: [UInt16: UInt32] = [
      36: 13, 48: 9, 49: 32, 51: 8, 117: 0xF728, 123: 0xF702, 124: 0xF703,
      125: 0xF701, 126: 0xF700, 115: 0xF729, 119: 0xF72B, 116: 0xF72C, 121: 0xF72D,
      122: 0xF704, 120: 0xF705, 99: 0xF706, 118: 0xF707, 96: 0xF708, 97: 0xF709,
      98: 0xF70A, 100: 0xF70B, 101: 0xF70C, 109: 0xF70D, 103: 0xF70E, 111: 0xF70F,
    ]
    if let code = mappedKeys[key], let scalar = UnicodeScalar(code) {
      item.keyEquivalent = String(scalar)
    } else if keyLabel.count == 1 {
      item.keyEquivalent = keyLabel.lowercased()
    }
    item.keyEquivalentModifierMask = flags
  }

  init?(event: NSEvent) {
    var flags: UInt32 = 0
    if event.modifierFlags.contains(.control) { flags |= UInt32(controlKey) }
    if event.modifierFlags.contains(.option) { flags |= UInt32(optionKey) }
    if event.modifierFlags.contains(.shift) { flags |= UInt32(shiftKey) }
    if event.modifierFlags.contains(.command) { flags |= UInt32(cmdKey) }
    key = event.keyCode
    modifiers = flags
    let labels: [UInt16: String] = [
      36: "↩", 48: "⇥", 49: ui("空格", "Space"), 51: "⌫", 117: "⌦", 123: "←", 124: "→",
      125: "↓", 126: "↑", 115: "Home", 119: "End", 116: "PgUp", 121: "PgDn",
      122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7",
      100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
    ]
    keyLabel = labels[key] ?? (event.charactersIgnoringModifiers ?? "")
      .trimmingCharacters(in: .controlCharacters).uppercased()
    guard isValid else { return nil }
  }
}

/// Registers a single user-selected key combination with the system.
final class DesktopVisibilityHotKey {
  private var registration: EventHotKeyRef?
  private var handler: EventHandlerRef?
  private var held = false
  private let identifier = EventHotKeyID(signature: 0x44464F4C, id: UInt32.random(in: 1...UInt32.max))
  private let action: () -> Void

  init?(shortcut: DesktopVisibilityShortcut, action: @escaping () -> Void) {
    guard shortcut.isValid else { return nil }
    self.action = action
    let target = GetApplicationEventTarget()
    var events = [
      EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
      EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
    ]
    let installed = InstallEventHandler(
      target,
      { _, event, context in
        guard let event, let context else { return OSStatus(eventNotHandledErr) }
        let shortcut = Unmanaged<DesktopVisibilityHotKey>.fromOpaque(context).takeUnretainedValue()
        var identifier = EventHotKeyID()
        let status = GetEventParameter(
          event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
          nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier)
        guard status == noErr, identifier.signature == shortcut.identifier.signature,
          identifier.id == shortcut.identifier.id
        else { return OSStatus(eventNotHandledErr) }
        if GetEventKind(event) == UInt32(kEventHotKeyReleased) {
          shortcut.held = false
        } else if !shortcut.held {
          shortcut.held = true
          shortcut.action()
        }
        return noErr
      },
      events.count, &events, Unmanaged.passUnretained(self).toOpaque(), &handler)
    guard installed == noErr else { return nil }
    guard RegisterEventHotKey(
      UInt32(shortcut.key), shortcut.modifiers, identifier, target,
      UInt32(kEventHotKeyExclusive), &registration) == noErr
    else {
      if let handler { RemoveEventHandler(handler) }
      handler = nil
      return nil
    }
  }

  deinit {
    if let registration { UnregisterEventHotKey(registration) }
    if let handler { RemoveEventHandler(handler) }
  }
}
