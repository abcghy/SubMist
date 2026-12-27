/// What SubMist knows about screen recording permission. The system only says whether this process can capture,
/// so the rest follows from whether SubMist has asked before.
public enum ScreenCaptureAccess: Equatable, Sendable {
  case granted
  /// SubMist has never asked, so the system will show its prompt.
  case notRequested
  /// Asked in an earlier run and still not allowed. The system does not prompt again, only its settings can change this.
  case denied
  /// Asked in this run and still not allowed. A switch turned on in the system settings only applies to a new process.
  case needsRestart

  public init(canCapture: Bool, hasRequested: Bool, hasRequestedThisRun: Bool) {
    if canCapture {
      self = .granted
    } else if hasRequestedThisRun {
      self = .needsRestart
    } else if hasRequested {
      self = .denied
    } else {
      self = .notRequested
    }
  }
}

/// Decides what happens between the user asking for subtitle detection and SubMist being allowed to capture.
/// The platform layer reports events and carries out the returned effects in order.
public struct ScreenCapturePermissionFlow: Equatable, Sendable {
  /// What the guide is showing.
  public enum Page: Hashable, CaseIterable, Sendable {
    /// Why the permission is needed, before the system asks for it.
    case explanation
    case denied
    case needsRestart
  }

  public enum Event: Equatable, Sendable {
    /// The user asked for something that needs a picture of the screen.
    case detectionWanted(ScreenCaptureAccess)
    case continueChosen
    case requestReturned(granted: Bool)
    case openSettingsChosen
    case drawManuallyChosen
    /// "Not Now", Escape or the close button.
    case dismissed
  }

  public enum Effect: Equatable, Sendable {
    /// Bring the guide to the front, on the page in `page`.
    case showGuide
    case closeGuide
    /// The only effect that may make the system prompt. It only ever follows a choice the user made in the guide.
    case requestAccess
    case openSettings
    case detectSubtitles
    case drawManually
  }

  /// The page the guide shows, or nil while there is no guide.
  public private(set) var page: Page?

  public init() {}

  public mutating func handle(_ event: Event) -> [Effect] {
    switch event {
    case .detectionWanted(let access):
      switch access {
      case .granted:
        guard page != nil else { return [.detectSubtitles] }
        page = nil
        return [.closeGuide, .detectSubtitles]
      case .notRequested: page = .explanation
      case .denied: page = .denied
      case .needsRestart: page = .needsRestart
      }
      return [.showGuide]

    case .continueChosen:
      return page == .explanation ? [.requestAccess] : []

    case .requestReturned(let granted):
      guard page != nil else { return [] }
      guard granted else {
        // The system answers at once, maybe while its own prompt is still up. So "no" is not yet a refusal, and
        // nothing may start by itself that would cover the prompt: the guide stays and offers drawing by hand.
        page = .needsRestart
        return []
      }
      page = nil
      return [.closeGuide, .detectSubtitles]

    case .openSettingsChosen:
      // Asking again shows no second prompt, but puts SubMist back into the list if the user removed it there.
      return page == .denied || page == .needsRestart ? [.requestAccess, .openSettings] : []

    case .drawManuallyChosen:
      guard page != nil else { return [] }
      page = nil
      return [.closeGuide, .drawManually]

    case .dismissed:
      guard page != nil else { return [] }
      page = nil
      return [.closeGuide]
    }
  }
}
