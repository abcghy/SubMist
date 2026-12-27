/// One on-screen window, as reported by the platform.
public struct WindowSnapshot: Equatable, Sendable {
  public var id: Int
  /// The app the window belongs to.
  public var owner: Int
  public var frame: Rect
  /// False for menus, the Dock, floating panels and anything else that is not an ordinary window.
  public var isNormalLevel: Bool

  public init(id: Int, owner: Int = 0, frame: Rect, isNormalLevel: Bool = true) {
    self.id = id
    self.owner = owner
    self.frame = frame
    self.isNormalLevel = isNormalLevel
  }
}

/// Where the blur has to sit among the other windows.
public enum OverlayStacking: Equatable, Sendable {
  /// The player is not on screen, so neither is the blur.
  case hidden
  /// Above all ordinary windows. A click that brings the player to the front cannot cover the blur, so subtitles never flash.
  case floating
  /// Just above the player and below whatever covers it, so the blur never hides another app.
  case directlyAbovePlayer

  /// - Parameters:
  ///   - windows: all on-screen windows, front to back.
  ///   - player: the window playing the video.
  ///   - overlay: the blur itself, which is ignored.
  ///   - area: the part of the screen the blur covers.
  public static func decide(windows: [WindowSnapshot], player: Int, overlay: Int, area: Rect) -> OverlayStacking {
    guard let playerIndex = windows.firstIndex(where: { $0.id == player }) else { return .hidden }
    let covered = windows[..<playerIndex].contains { $0.id != overlay && $0.isNormalLevel && $0.frame.overlaps(area) }
    return covered ? .directlyAbovePlayer : .floating
  }

  /// True when the player is off-screen or another ordinary window in front of it covers the blur bar or toolbar.
  public static func isToolbarBlocked(
    windows: [WindowSnapshot], player: Int, ownWindowIDs: Set<Int>, area: Rect, toolbar: Rect? = nil
  ) -> Bool {
    guard let playerIndex = windows.firstIndex(where: { $0.id == player }) else { return true }
    return windows[..<playerIndex].contains { window in
      guard window.isNormalLevel, !ownWindowIDs.contains(window.id) else { return false }
      if window.frame.overlaps(area) { return true }
      if let toolbar, window.frame.overlaps(toolbar) { return true }
      return false
    }
  }
}
