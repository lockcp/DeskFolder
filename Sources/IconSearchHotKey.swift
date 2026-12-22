import Carbon

/// Reserves only Control-F through the system hot key service.
final class IconSearchHotKey {
  private var registration: EventHotKeyRef?
  private var handler: EventHandlerRef?
  private var held = false
  private let action: () -> Void
  private static let identifier = EventHotKeyID(signature: 0x44464F4C, id: 1) // DFOL

  init?(action: @escaping () -> Void) {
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
        var identifier = EventHotKeyID()
        let status = GetEventParameter(
          event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
          nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier)
        guard status == noErr, identifier.signature == IconSearchHotKey.identifier.signature,
          identifier.id == IconSearchHotKey.identifier.id
        else { return OSStatus(eventNotHandledErr) }
        let shortcut = Unmanaged<IconSearchHotKey>.fromOpaque(context).takeUnretainedValue()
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
      UInt32(kVK_ANSI_F), UInt32(controlKey), Self.identifier, target, 0, &registration) == noErr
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
