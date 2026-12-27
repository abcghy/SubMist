/// User-selectable interface language for SubMist.
public enum AppLanguage: String, Codable, CaseIterable, Hashable, Sendable {
  case system
  case english = "en"
  case simplifiedChinese = "zh-Hans"

  /// BCP-47 language identifier when overriding the system language, or nil to follow the system.
  public var localeIdentifier: String? {
    switch self {
    case .system: nil
    case .english: "en"
    case .simplifiedChinese: "zh-Hans"
    }
  }

  /// Value to write to `AppleLanguages`, or nil to clear the override and follow the system.
  public var appleLanguagesOverride: [String]? {
    localeIdentifier.map { [$0] }
  }
}

/// Steps in the first-launch guide (capped at three steps).
public enum OnboardingStep: Int, CaseIterable, Hashable, Sendable {
  case welcome = 0
  case drawArea = 1
  case controls = 2

  public static var count: Int { allCases.count }

  /// 1-based step number for user-facing labels.
  public var displayNumber: Int { rawValue + 1 }

  public var isFirst: Bool { self == Self.allCases.first }
  public var isLast: Bool { self == Self.allCases.last }

  public var previous: OnboardingStep? {
    OnboardingStep(rawValue: rawValue - 1)
  }

  public var next: OnboardingStep? {
    OnboardingStep(rawValue: rawValue + 1)
  }
}
