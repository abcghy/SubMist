/// Global shortcut actions supported by SubMist.
public enum HotKeyAction: String, Codable, CaseIterable, Hashable, Sendable {
  case toggleBlur
  case peek
}

/// Platform-independent keyboard modifier flags for global shortcuts.
public struct HotKeyModifiers: OptionSet, Codable, Hashable, Sendable {
  public let rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }

  public static let command = HotKeyModifiers(rawValue: 1 << 0)
  public static let option = HotKeyModifiers(rawValue: 1 << 1)
  public static let control = HotKeyModifiers(rawValue: 1 << 2)
  public static let shift = HotKeyModifiers(rawValue: 1 << 3)

  /// Standard macOS menu modifier order: ⌃ ⌥ ⇧ ⌘.
  public var symbols: String {
    var result = ""
    if contains(.control) { result += "⌃" }
    if contains(.option) { result += "⌥" }
    if contains(.shift) { result += "⇧" }
    if contains(.command) { result += "⌘" }
    return result
  }
}

/// A global keyboard shortcut identified by a virtual key code and modifier keys.
public struct HotKey: Codable, Hashable, Sendable {
  public var keyCode: UInt32
  public var modifiers: HotKeyModifiers

  public init(keyCode: UInt32, modifiers: HotKeyModifiers) {
    self.keyCode = keyCode
    self.modifiers = modifiers
  }

  /// Function keys F1–F20 (macOS virtual key codes), which are safe to bind without modifiers.
  public static let functionKeyCodes: Set<UInt32> = [
    122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111,  // F1–F12
    105, 107, 113, 106, 64, 79, 80, 90,  // F13–F20
  ]

  /// Global shortcuts must include Command, Option or Control so they do not hijack ordinary typing,
  /// unless the key itself is a function key (F1–F20).
  public var isValid: Bool {
    !modifiers.intersection([.command, .option, .control]).isEmpty || Self.functionKeyCodes.contains(keyCode)
  }
}

/// Configured shortcuts for all actions.
public struct HotKeyBindings: Codable, Equatable, Sendable {
  public var toggleBlur: HotKey?
  public var peek: HotKey?

  /// Defaults chosen to avoid macOS and common video player shortcuts, and to be comfortable to press and hold with one hand:
  /// - Toggle blur: ⌥⇧B (virtual key code 11 = ANSI B)
  /// - Hold to peek: ⌥⇧Space (virtual key code 49 = Space)
  public static let standard = HotKeyBindings(
    toggleBlur: HotKey(keyCode: 11, modifiers: [.option, .shift]),
    peek: HotKey(keyCode: 49, modifiers: [.option, .shift])
  )

  public init(toggleBlur: HotKey? = Self.standard.toggleBlur, peek: HotKey? = Self.standard.peek) {
    self.toggleBlur = toggleBlur
    self.peek = peek
  }

  public subscript(action: HotKeyAction) -> HotKey? {
    get {
      switch action {
      case .toggleBlur: toggleBlur
      case .peek: peek
      }
    }
    set {
      switch action {
      case .toggleBlur: toggleBlur = newValue
      case .peek: peek = newValue
      }
    }
  }

  /// Another action already assigned to `hotKey`, if any.
  public func conflictingAction(for hotKey: HotKey, excluding action: HotKeyAction) -> HotKeyAction? {
    for other in HotKeyAction.allCases where other != action {
      if self[other] == hotKey { return other }
    }
    return nil
  }
}

/// Why a global shortcut could not be registered.
public enum HotKeyIssueKind: Equatable, Sendable {
  /// Missing a primary modifier (Command, Option or Control) on a non-function key.
  case invalid
  /// Already assigned to another SubMist action.
  case duplicate(HotKeyAction)
  /// Conflicts with an enabled macOS system shortcut.
  case systemConflict
  /// Already registered exclusively by another app.
  case appConflict
  /// Rejected by the OS for another reason (carries OSStatus).
  case registrationFailed(Int32)
}

/// A registration conflict or failure for one action.
public struct HotKeyIssue: Equatable, Sendable {
  public var action: HotKeyAction
  public var hotKey: HotKey
  public var kind: HotKeyIssueKind

  public init(action: HotKeyAction, hotKey: HotKey, kind: HotKeyIssueKind) {
    self.action = action
    self.hotKey = hotKey
    self.kind = kind
  }
}
