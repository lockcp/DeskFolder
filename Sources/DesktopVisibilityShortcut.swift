import AppKit
import Carbon

struct DesktopVisibilityShortcut: Codable, Equatable {
  let key: UInt16
  let modifiers: UInt32
  let keyLabel: String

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

  init?(event: NSEvent) {
    var flags: UInt32 = 0
    if event.modifierFlags.contains(.control) { flags |= UInt32(controlKey) }
    if event.modifierFlags.contains(.option) { flags |= UInt32(optionKey) }
    if event.modifierFlags.contains(.shift) { flags |= UInt32(shiftKey) }
    if event.modifierFlags.contains(.command) { flags |= UInt32(cmdKey) }
    key = event.keyCode
    modifiers = flags
    let labels: [UInt16: String] = [
      36: "↩", 48: "⇥", 49: "空格", 51: "⌫", 117: "⌦", 123: "←", 124: "→",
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
