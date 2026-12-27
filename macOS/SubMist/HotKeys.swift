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
  var onDrawArea: () -> Void
  var onDetectSubtitles: () -> Void

  private nonisolated(unsafe) var handlerRef: EventHandlerRef?
  private nonisolated(unsafe) var registeredRefs: [HotKeyAction: EventHotKeyRef] = [:]
  private var registeredKeys: [HotKeyAction: HotKey] = [:]
  private var actionToID: [HotKeyAction: UInt32] = [:]
  private var idToAction: [UInt32: HotKeyAction] = [:]
  private var nextCarbonID: UInt32 = 1
  private var isPeekKeyHeld = false
  private nonisolated(unsafe) var releaseWatchdog: Timer?
  private nonisolated(unsafe) var workspaceObservers: [NSObjectProtocol] = []

  init(
    onToggleBlur: @escaping () -> Void,
    onPeekChange: @escaping (Bool) -> Void,
    onDrawArea: @escaping () -> Void = {},
    onDetectSubtitles: @escaping () -> Void = {}
  ) {
    self.onToggleBlur = onToggleBlur
    self.onPeekChange = onPeekChange
    self.onDrawArea = onDrawArea
    self.onDetectSubtitles = onDetectSubtitles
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

  func carbonID(for action: HotKeyAction) -> UInt32? {
    actionToID[action]
  }

  func isRegistered(_ action: HotKeyAction) -> Bool {
    registeredRefs[action] != nil
  }

  /// Re-registers all shortcuts in `bindings`. Returns any registration conflicts or failures keyed by action.
  @discardableResult
  func apply(_ bindings: HotKeyBindings) -> [HotKeyAction: HotKeyIssue] {
    unregisterAll()
    var issues: [HotKeyAction: HotKeyIssue] = [:]
    var claimed: [HotKey: HotKeyAction] = [:]

    for action in HotKeyAction.allCases {
      guard let hotKey = bindings[action] else { continue }
      if !hotKey.isValid(for: action) {
        issues[action] = HotKeyIssue(action: action, hotKey: hotKey, kind: .invalid)
        continue
      }
      if hotKey.isReservedCommonShortcut {
        issues[action] = HotKeyIssue(action: action, hotKey: hotKey, kind: .reserved)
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
      if let issue = register(hotKey, for: action) {
        issues[action] = issue
      } else {
        claimed[hotKey] = action
      }
    }
    return issues
  }

  /// Transactionally updates one action's registration. If validation or OS registration fails,
  /// the existing registration for `action` (and every other action) stays intact.
  @discardableResult
  func set(_ hotKey: HotKey?, for action: HotKeyAction, in currentBindings: HotKeyBindings) -> HotKeyIssue? {
    if let issue = currentBindings.validate(hotKey, for: action) { return issue }
    guard let hotKey else {
      unregister(action)
      return nil
    }
    if registeredKeys[action] == hotKey { return nil }
    if Self.hasSystemConflict(hotKey) {
      return HotKeyIssue(action: action, hotKey: hotKey, kind: .systemConflict)
    }
    return register(hotKey, for: action)
  }

  func unregisterAll() {
    cancelPeek()
    for ref in registeredRefs.values { UnregisterEventHotKey(ref) }
    registeredRefs.removeAll()
    registeredKeys.removeAll()
    actionToID.removeAll()
    idToAction.removeAll()
  }

  /// Ends an in-progress hotkey peek if one is active (for example when all players quit).
  func cancelPeek() {
    releaseWatchdog?.invalidate()
    releaseWatchdog = nil
    guard isPeekKeyHeld else { return }
    isPeekKeyHeld = false
    onPeekChange(false)
  }

  private func register(_ hotKey: HotKey, for action: HotKeyAction) -> HotKeyIssue? {
    let id = nextCarbonID
    nextCarbonID &+= 1
    var newRef: EventHotKeyRef?
    let status = RegisterEventHotKey(
      hotKey.keyCode, hotKey.modifiers.carbonFlags, EventHotKeyID(signature: Self.signature, id: id),
      GetEventDispatcherTarget(), OptionBits(kEventHotKeyExclusive), &newRef)
    guard status == noErr, let newRef else {
      let kind: HotKeyIssueKind = status == OSStatus(eventHotKeyExistsErr) ? .appConflict : .registrationFailed(status)
      return HotKeyIssue(action: action, hotKey: hotKey, kind: kind)
    }
    // Only replace the previous binding after the new one succeeds so failures never drop a working key.
    unregister(action)
    registeredRefs[action] = newRef
    registeredKeys[action] = hotKey
    actionToID[action] = id
    idToAction[id] = action
    return nil
  }

  private func unregister(_ action: HotKeyAction) {
    if action == .peek { cancelPeek() }
    if let oldRef = registeredRefs.removeValue(forKey: action) {
      UnregisterEventHotKey(oldRef)
    }
    if let oldID = actionToID.removeValue(forKey: action) {
      idToAction.removeValue(forKey: oldID)
    }
    registeredKeys.removeValue(forKey: action)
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

  static func displayString(
    for hotKey: HotKey, table: String? = nil, bundle: Bundle = .main, locale: Locale = .current
  ) -> String {
    hotKey.modifiers.symbols + keyName(for: hotKey.keyCode, table: table, bundle: bundle, locale: locale)
  }

  static func actionName(
    for action: HotKeyAction, table: String? = nil, bundle: Bundle = .main, locale: Locale = .current
  ) -> String {
    switch action {
    case .toggleBlur: String(localized: "Show / Hide Blur", table: table, bundle: bundle, locale: locale)
    case .peek: String(localized: "Hold to Peek", table: table, bundle: bundle, locale: locale)
    case .drawArea: String(localized: "Draw Area to Blur", table: table, bundle: bundle, locale: locale)
    case .detectSubtitles: String(localized: "Detect Subtitles", table: table, bundle: bundle, locale: locale)
    }
  }

  static func localizedMessage(
    for issue: HotKeyIssue, table: String? = nil, bundle: Bundle = .main, locale: Locale = .current
  ) -> String {
    let action = actionName(for: issue.action, table: table, bundle: bundle, locale: locale)
    let shortcut = displayString(for: issue.hotKey, table: table, bundle: bundle, locale: locale)
    switch issue.kind {
    case .invalid:
      switch issue.action {
      case .toggleBlur, .drawArea, .detectSubtitles:
        return String(
          localized: "\(action) (\(shortcut)) needs Command, Option, or Control, or a function key.",
          table: table, bundle: bundle, locale: locale)
      case .peek:
        return String(
          localized: "\(action) (\(shortcut)) needs Command, Option, or Control.",
          table: table, bundle: bundle, locale: locale)
      }
    case .reserved:
      return String(
        localized: "\(action) (\(shortcut)) is a common macOS shortcut and cannot be used globally.",
        table: table, bundle: bundle, locale: locale)
    case .duplicate(let other):
      let otherName = actionName(for: other, table: table, bundle: bundle, locale: locale)
      return String(
        localized: "\(action) (\(shortcut)) is already assigned to \(otherName).",
        table: table, bundle: bundle, locale: locale)
    case .systemConflict:
      return String(
        localized: "\(action) (\(shortcut)) conflicts with a macOS system shortcut.",
        table: table, bundle: bundle, locale: locale)
    case .appConflict:
      return String(
        localized: "\(action) (\(shortcut)) is already used by another app.",
        table: table, bundle: bundle, locale: locale)
    case .registrationFailed:
      return String(
        localized: "Could not register \(action) (\(shortcut)).",
        table: table, bundle: bundle, locale: locale)
    }
  }

  static func presentIssues(
    _ issues: [HotKeyIssue], table: String? = nil, bundle: Bundle = .main, locale: Locale = .current
  ) {
    guard !issues.isEmpty else { return }
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = String(localized: "Global Shortcut Unavailable", table: table, bundle: bundle, locale: locale)
    alert.informativeText = issues.map { localizedMessage(for: $0, table: table, bundle: bundle, locale: locale) }.joined(separator: "\n")
    alert.addButton(withTitle: String(localized: "OK", table: table, bundle: bundle, locale: locale))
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
    guard let action = idToAction[id] else { return OSStatus(eventNotHandledErr) }
    switch (action, Int(kind)) {
    case (.toggleBlur, kEventHotKeyPressed):
      onToggleBlur()
    case (.drawArea, kEventHotKeyPressed):
      onDrawArea()
    case (.detectSubtitles, kEventHotKeyPressed):
      onDetectSubtitles()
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
    // Peek always requires at least one primary modifier; if modifiers cannot be verified or are released, end peek.
    guard let required = registeredKeys[.peek]?.modifiers.appKitFlags, !required.isEmpty,
      NSEvent.modifierFlags.contains(required)
    else {
      cancelPeek()
      return
    }
  }

  private static func keyName(for keyCode: UInt32, table: String?, bundle: Bundle, locale: Locale) -> String {
    switch Int(keyCode) {
    case kVK_Space: return String(localized: "Space", table: table, bundle: bundle, locale: locale)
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
