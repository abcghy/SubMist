import AppKit
import Carbon.HIToolbox
import SubMistCore

/// Registers and handles global keyboard shortcuts using Carbon's `RegisterEventHotKey`,
/// which requires no Accessibility or Input Monitoring permission.
@MainActor
final class HotKeys {
  private static let defaultsKey = "hotKeys"
  /// Four-char signature "SMST" to distinguish our Carbon hotkey events.
  private static let signature: OSType = 0x534D_5354

  var onToggleBlur: () -> Void
  var onPeekChange: (Bool) -> Void

  private nonisolated(unsafe) var handlerRef: EventHandlerRef?
  private nonisolated(unsafe) var registeredRefs: [HotKeyAction: EventHotKeyRef] = [:]
  private var registeredKeys: [HotKeyAction: HotKey] = [:]
  private var isPeekKeyHeld = false
  private nonisolated(unsafe) var releaseWatchdog: Timer?
  private nonisolated(unsafe) var workspaceObservers: [NSObjectProtocol] = []

  init(onToggleBlur: @escaping () -> Void, onPeekChange: @escaping (Bool) -> Void) {
    self.onToggleBlur = onToggleBlur
    self.onPeekChange = onPeekChange
    installEventHandler()
    observeWorkspace()
  }

  deinit {
    nonisolated(unsafe) let handler = handlerRef
    nonisolated(unsafe) let refs = Array(registeredRefs.values)
    nonisolated(unsafe) let observers = workspaceObservers
    nonisolated(unsafe) let watchdog = releaseWatchdog
    let cleanup: @Sendable () -> Void = {
      watchdog?.invalidate()
      for ref in refs { UnregisterEventHotKey(ref) }
      if let handler { RemoveEventHandler(handler) }
      let center = NSWorkspace.shared.notificationCenter
      for observer in observers { center.removeObserver(observer) }
    }
    if Thread.isMainThread {
      cleanup()
    } else {
      DispatchQueue.main.async(execute: cleanup)
    }
  }

  // MARK: - Persistence

  static func loadBindings(from defaults: UserDefaults) -> HotKeyBindings {
    guard let data = defaults.data(forKey: defaultsKey),
      let decoded = try? JSONDecoder().decode(HotKeyBindings.self, from: data)
    else { return .standard }
    return decoded
  }

  static func saveBindings(_ bindings: HotKeyBindings, to defaults: UserDefaults) {
    if let data = try? JSONEncoder().encode(bindings) {
      defaults.set(data, forKey: defaultsKey)
    }
  }

  // MARK: - Registration

  /// Re-registers all shortcuts in `bindings`. Returns any registration conflicts or failures keyed by action.
  /// Pass `priorityOrder` so an existing binding stays active if a newly edited action duplicates it.
  @discardableResult
  func apply(_ bindings: HotKeyBindings, priorityOrder: [HotKeyAction] = HotKeyAction.allCases) -> [HotKeyAction: HotKeyIssue] {
    unregisterAll()
    var issues: [HotKeyAction: HotKeyIssue] = [:]
    var claimed: [HotKey: HotKeyAction] = [:]

    for action in priorityOrder {
      guard let hotKey = bindings[action] else { continue }
      if !hotKey.isValid {
        issues[action] = HotKeyIssue(action: action, hotKey: hotKey, kind: .invalid)
        continue
      }
      if let existing = claimed[hotKey] {
        issues[action] = HotKeyIssue(action: action, hotKey: hotKey, kind: .duplicate(existing))
        continue
      }
      if Self.hasSystemConflict(hotKey) {
        issues[action] = HotKeyIssue(action: action, hotKey: hotKey, kind: .systemConflict)
        continue
      }

      var ref: EventHotKeyRef?
      let status = RegisterEventHotKey(
        hotKey.keyCode, hotKey.modifiers.carbonFlags, EventHotKeyID(signature: Self.signature, id: action.carbonID),
        GetEventDispatcherTarget(), OptionBits(kEventHotKeyExclusive), &ref)
      if status == noErr, let ref {
        registeredRefs[action] = ref
        registeredKeys[action] = hotKey
        claimed[hotKey] = action
      } else if status == OSStatus(eventHotKeyExistsErr) {
        issues[action] = HotKeyIssue(action: action, hotKey: hotKey, kind: .appConflict)
      } else {
        issues[action] = HotKeyIssue(action: action, hotKey: hotKey, kind: .registrationFailed(status))
      }
    }
    return issues
  }

  func unregisterAll() {
    cancelPeek()
    for ref in registeredRefs.values { UnregisterEventHotKey(ref) }
    registeredRefs.removeAll()
    registeredKeys.removeAll()
  }

  /// Ends an in-progress hotkey peek if one is active (for example when all players quit).
  func cancelPeek() {
    releaseWatchdog?.invalidate()
    releaseWatchdog = nil
    guard isPeekKeyHeld else { return }
    isPeekKeyHeld = false
    onPeekChange(false)
  }

  // MARK: - Conflict Detection & Formatting

  /// Checks whether `hotKey` matches an enabled macOS system symbolic shortcut (e.g. Spotlight, Screenshots).
  static func hasSystemConflict(_ hotKey: HotKey) -> Bool {
    var unmanaged: Unmanaged<CFArray>?
    guard CopySymbolicHotKeys(&unmanaged) == noErr,
      let entries = unmanaged?.takeRetainedValue() as? [[String: Any]]
    else { return false }
    let targetMods = hotKey.modifiers.carbonFlags
    for entry in entries {
      guard (entry[kHISymbolicHotKeyEnabled as String] as? Bool) == true,
        let code = entry[kHISymbolicHotKeyCode as String] as? UInt32,
        let mods = entry[kHISymbolicHotKeyModifiers as String] as? UInt32
      else { continue }
      if code == hotKey.keyCode && mods == targetMods { return true }
    }
    return false
  }

  static func displayString(for hotKey: HotKey) -> String {
    hotKey.modifiers.symbols + keyName(for: hotKey.keyCode)
  }

  static func actionName(for action: HotKeyAction) -> String {
    switch action {
    case .toggleBlur: String(localized: "Show / Hide Blur")
    case .peek: String(localized: "Hold to Peek")
    }
  }

  static func localizedMessage(for issue: HotKeyIssue) -> String {
    let action = actionName(for: issue.action)
    let shortcut = displayString(for: issue.hotKey)
    switch issue.kind {
    case .invalid:
      return String(localized: "\(action) (\(shortcut)) needs Command, Option, or Control, or a function key.")
    case .duplicate(let other):
      let otherName = actionName(for: other)
      return String(localized: "\(action) (\(shortcut)) is already assigned to \(otherName).")
    case .systemConflict:
      return String(localized: "\(action) (\(shortcut)) conflicts with a macOS system shortcut.")
    case .appConflict:
      return String(localized: "\(action) (\(shortcut)) is already used by another app.")
    case .registrationFailed:
      return String(localized: "Could not register \(action) (\(shortcut)).")
    }
  }

  static func presentIssues(_ issues: [HotKeyIssue]) {
    guard !issues.isEmpty else { return }
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = String(localized: "Global Shortcut Unavailable")
    alert.informativeText = issues.map(localizedMessage(for:)).joined(separator: "\n")
    alert.addButton(withTitle: String(localized: "OK"))
    NSApp.activate()
    alert.runModal()
  }

  // MARK: - Carbon Event Handling

  private func installEventHandler() {
    var types = [
      EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
      EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
    ]
    let callback: EventHandlerUPP = { _, event, userData in
      guard let event, let userData else { return OSStatus(eventNotHandledErr) }
      var hotKeyID = EventHotKeyID()
      let status = GetEventParameter(
        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
        MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
      guard status == noErr, hotKeyID.signature == HotKeys.signature else { return OSStatus(eventNotHandledErr) }
      let kind = GetEventKind(event)
      return MainActor.assumeIsolated {
        Unmanaged<HotKeys>.fromOpaque(userData).takeUnretainedValue().handle(id: hotKeyID.id, kind: kind)
      }
    }
    InstallEventHandler(
      GetEventDispatcherTarget(), callback, types.count, &types, Unmanaged.passUnretained(self).toOpaque(), &handlerRef)
  }

  private func handle(id: UInt32, kind: UInt32) -> OSStatus {
    guard let action = HotKeyAction(carbonID: id) else { return OSStatus(eventNotHandledErr) }
    switch (action, Int(kind)) {
    case (.toggleBlur, kEventHotKeyPressed):
      onToggleBlur()
    case (.peek, kEventHotKeyPressed):
      guard !isPeekKeyHeld else { return noErr }
      isPeekKeyHeld = true
      startReleaseWatchdog()
      onPeekChange(true)
    case (.peek, kEventHotKeyReleased):
      cancelPeek()
    default:
      break
    }
    return noErr
  }

  // MARK: - Release Safeguards

  private func observeWorkspace() {
    let center = NSWorkspace.shared.notificationCenter
    for name in [
      NSWorkspace.sessionDidResignActiveNotification,
      NSWorkspace.screensDidSleepNotification,
      NSWorkspace.willSleepNotification,
    ] {
      workspaceObservers.append(
        center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.cancelPeek() }
        })
    }
    workspaceObservers.append(
      center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.checkPeekStillHeld() }
      })
  }

  /// While peeking with a modifier shortcut, periodically verifies that the modifiers are still held and
  /// Secure Event Input is not active, so releasing keys during an app switch or password prompt never sticks.
  /// Runs only while peeking, so idle CPU cost is zero.
  private func startReleaseWatchdog() {
    releaseWatchdog?.invalidate()
    let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.checkPeekStillHeld() }
    }
    RunLoop.main.add(timer, forMode: .common)
    releaseWatchdog = timer
  }

  private func checkPeekStillHeld() {
    guard isPeekKeyHeld else { return }
    // When another app enables Secure Event Input (e.g. password fields), Carbon stops delivering key-up events.
    if IsSecureEventInputEnabled() {
      cancelPeek()
      return
    }
    if let required = registeredKeys[.peek]?.modifiers.appKitFlags, !required.isEmpty {
      if !NSEvent.modifierFlags.contains(required) {
        cancelPeek()
      }
    }
  }

  private static func keyName(for keyCode: UInt32) -> String {
    switch Int(keyCode) {
    case kVK_Space: return String(localized: "Space")
    case kVK_Return, kVK_ANSI_KeypadEnter: return "↩"
    case kVK_Tab: return "⇥"
    case kVK_Delete: return "⌫"
    case kVK_ForwardDelete: return "⌦"
    case kVK_Escape: return "⎋"
    case kVK_LeftArrow: return "←"
    case kVK_RightArrow: return "→"
    case kVK_UpArrow: return "↑"
    case kVK_DownArrow: return "↓"
    case kVK_Home: return "↖"
    case kVK_End: return "↘"
    case kVK_PageUp: return "⇞"
    case kVK_PageDown: return "⇟"
    case kVK_F1: return "F1"
    case kVK_F2: return "F2"
    case kVK_F3: return "F3"
    case kVK_F4: return "F4"
    case kVK_F5: return "F5"
    case kVK_F6: return "F6"
    case kVK_F7: return "F7"
    case kVK_F8: return "F8"
    case kVK_F9: return "F9"
    case kVK_F10: return "F10"
    case kVK_F11: return "F11"
    case kVK_F12: return "F12"
    case kVK_F13: return "F13"
    case kVK_F14: return "F14"
    case kVK_F15: return "F15"
    case kVK_F16: return "F16"
    case kVK_F17: return "F17"
    case kVK_F18: return "F18"
    case kVK_F19: return "F19"
    case kVK_F20: return "F20"
    default: break
    }
    if let translated = translateASCIIKey(keyCode) { return translated.uppercased() }
    return "#\(keyCode)"
  }

  private static func translateASCIIKey(_ keyCode: UInt32) -> String? {
    guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
      let rawData = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
    else { return nil }
    let data = Unmanaged<CFData>.fromOpaque(rawData).takeUnretainedValue()
    guard let bytes = CFDataGetBytePtr(data) else { return nil }
    let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
    var deadKeyState: UInt32 = 0
    var chars = [UniChar](repeating: 0, count: 4)
    var length = 0
    let status = UCKeyTranslate(
      layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
      OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeyState, chars.count, &length, &chars)
    guard status == noErr, length > 0 else { return nil }
    return String(utf16CodeUnits: chars, count: length)
  }
}

extension HotKeyAction {
  fileprivate var carbonID: UInt32 {
    switch self {
    case .toggleBlur: 1
    case .peek: 2
    }
  }

  fileprivate init?(carbonID: UInt32) {
    switch carbonID {
    case 1: self = .toggleBlur
    case 2: self = .peek
    default: return nil
    }
  }
}

extension HotKeyModifiers {
  var carbonFlags: UInt32 {
    var flags: UInt32 = 0
    if contains(.command) { flags |= UInt32(cmdKey) }
    if contains(.option) { flags |= UInt32(optionKey) }
    if contains(.control) { flags |= UInt32(controlKey) }
    if contains(.shift) { flags |= UInt32(shiftKey) }
    return flags
  }

  var appKitFlags: NSEvent.ModifierFlags {
    var flags: NSEvent.ModifierFlags = []
    if contains(.command) { flags.insert(.command) }
    if contains(.option) { flags.insert(.option) }
    if contains(.control) { flags.insert(.control) }
    if contains(.shift) { flags.insert(.shift) }
    return flags
  }

  init(appKitFlags: NSEvent.ModifierFlags) {
    var result: HotKeyModifiers = []
    if appKitFlags.contains(.command) { result.insert(.command) }
    if appKitFlags.contains(.option) { result.insert(.option) }
    if appKitFlags.contains(.control) { result.insert(.control) }
    if appKitFlags.contains(.shift) { result.insert(.shift) }
    self = result
  }
}
