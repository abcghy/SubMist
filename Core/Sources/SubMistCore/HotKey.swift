/// Global shortcut actions supported by SubMist.
public enum HotKeyAction: String, Codable, CaseIterable, Hashable, Sendable {
  case toggleBlur
  case peek
  case drawArea
  case detectSubtitles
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

  /// Function keys F1–F20 (macOS virtual key codes), which are safe for one-shot actions without modifiers.
  public static let functionKeyCodes: Set<UInt32> = [
    122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111,  // F1–F12
    105, 107, 113, 106, 64, 79, 80, 90,  // F13–F20
  ]

  /// Common single-Command macOS app/window shortcuts (⌘Q, ⌘W, ⌘C, ⌘V, etc.) that are not listed in
  /// Carbon's symbolic hotkeys, so registering them globally would break basic operations in every other app.
  public static let reservedCommandOnlyKeyCodes: Set<UInt32> = [
    0,  // A (Select All)
    1,  // S (Save)
    3,  // F (Find)
    4,  // H (Hide)
    6,  // Z (Undo)
    7,  // X (Cut)
    8,  // C (Copy)
    9,  // V (Paste)
    12,  // Q (Quit)
    13,  // W (Close Window)
    17,  // T (New Tab)
    35,  // P (Print)
    43,  // , (Settings)
    45,  // N (New)
    46,  // M (Minimize)
    48,  // Tab (App Switcher)
    49,  // Space (Spotlight)
  ]

  public var isReservedCommonShortcut: Bool {
    modifiers == [.command] && Self.reservedCommandOnlyKeyCodes.contains(keyCode)
  }

  /// Global shortcuts must include Command, Option or Control so they do not hijack ordinary typing.
  /// One-shot actions may also bind a bare function key; hold-to-peek always requires a primary modifier
  /// so release can be verified via `NSEvent.modifierFlags` without Input Monitoring permission if key-up is lost.
  public func isValid(for action: HotKeyAction) -> Bool {
    let hasPrimaryModifier = !modifiers.intersection([.command, .option, .control]).isEmpty
    switch action {
    case .toggleBlur, .drawArea, .detectSubtitles:
      return hasPrimaryModifier || Self.functionKeyCodes.contains(keyCode)
    case .peek:
      return hasPrimaryModifier
    }
  }
}

/// Configured shortcuts for all actions.
public struct HotKeyBindings: Codable, Equatable, Sendable {
  public var toggleBlur: HotKey?
  public var peek: HotKey?
  public var drawArea: HotKey?
  public var detectSubtitles: HotKey?

  /// Defaults chosen to avoid macOS and common video player shortcuts, and to be comfortable to press and hold with one hand:
  /// - Toggle blur: ⌥⇧B (virtual key code 11 = ANSI B)
  /// - Hold to peek: ⌥⇧Space (virtual key code 49 = Space)
  /// - Draw area to blur: ⌥⇧D (virtual key code 2 = ANSI D)
  /// - Detect subtitles: ⌥⇧S (virtual key code 1 = ANSI S)
  public static let standard = HotKeyBindings(
    toggleBlur: HotKey(keyCode: 11, modifiers: [.option, .shift]),
    peek: HotKey(keyCode: 49, modifiers: [.option, .shift]),
    drawArea: HotKey(keyCode: 2, modifiers: [.option, .shift]),
    detectSubtitles: HotKey(keyCode: 1, modifiers: [.option, .shift])
  )

  public init(
    toggleBlur: HotKey? = Self.standard.toggleBlur,
    peek: HotKey? = Self.standard.peek,
    drawArea: HotKey? = Self.standard.drawArea,
    detectSubtitles: HotKey? = Self.standard.detectSubtitles
  ) {
    self.toggleBlur = toggleBlur
    self.peek = peek
    self.drawArea = drawArea
    self.detectSubtitles = detectSubtitles
  }

  private enum CodingKeys: String, CodingKey {
    case toggleBlur, peek, drawArea, detectSubtitles
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    toggleBlur = try container.decodeIfPresent(HotKey.self, forKey: .toggleBlur)
    peek = try container.decodeIfPresent(HotKey.self, forKey: .peek)
    if container.contains(.drawArea) {
      drawArea = try container.decodeIfPresent(HotKey.self, forKey: .drawArea)
    } else {
      // Legacy preferences written before drawArea existed inherit the default unless it conflicts.
      let fallback = Self.standard.drawArea
      drawArea = (fallback != nil && fallback != toggleBlur && fallback != peek) ? fallback : nil
    }
    if container.contains(.detectSubtitles) {
      detectSubtitles = try container.decodeIfPresent(HotKey.self, forKey: .detectSubtitles)
    } else {
      // Legacy preferences written before detectSubtitles existed inherit the default unless it conflicts.
      let fallback = Self.standard.detectSubtitles
      detectSubtitles =
        (fallback != nil && fallback != toggleBlur && fallback != peek && fallback != drawArea) ? fallback : nil
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(toggleBlur, forKey: .toggleBlur)
    try container.encode(peek, forKey: .peek)
    try container.encode(drawArea, forKey: .drawArea)
    try container.encode(detectSubtitles, forKey: .detectSubtitles)
  }

  public subscript(action: HotKeyAction) -> HotKey? {
    get {
      switch action {
      case .toggleBlur: toggleBlur
      case .peek: peek
      case .drawArea: drawArea
      case .detectSubtitles: detectSubtitles
      }
    }
    set {
      switch action {
      case .toggleBlur: toggleBlur = newValue
      case .peek: peek = newValue
      case .drawArea: drawArea = newValue
      case .detectSubtitles: detectSubtitles = newValue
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

  /// Checks whether `hotKey` is valid for `action`, not a reserved common shortcut, and not a duplicate.
  public func validate(_ hotKey: HotKey?, for action: HotKeyAction) -> HotKeyIssue? {
    guard let hotKey else { return nil }
    if !hotKey.isValid(for: action) {
      return HotKeyIssue(action: action, hotKey: hotKey, kind: .invalid)
    }
    if hotKey.isReservedCommonShortcut {
      return HotKeyIssue(action: action, hotKey: hotKey, kind: .reserved)
    }
    if let other = conflictingAction(for: hotKey, excluding: action) {
      return HotKeyIssue(action: action, hotKey: hotKey, kind: .duplicate(other))
    }
    return nil
  }

  /// Applies `hotKey` to `action` only when valid and non-duplicate; preserves existing bindings otherwise.
  @discardableResult
  public mutating func update(_ hotKey: HotKey?, for action: HotKeyAction) -> HotKeyIssue? {
    if let issue = validate(hotKey, for: action) { return issue }
    self[action] = hotKey
    return nil
  }
}

/// Why a global shortcut could not be registered.
public enum HotKeyIssueKind: Equatable, Sendable {
  /// Missing a required primary modifier (or not a function key for one-shot actions).
  case invalid
  /// Matches a common macOS Command shortcut (such as ⌘W, ⌘Q, or ⌘C) that should not be hijacked globally.
  case reserved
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
