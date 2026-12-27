/// Finds the window playing the video each time the window list changes.
///
/// Window numbers are not enough: while entering full screen the system shows a temporary window instead of the player's,
/// and some apps use a new window for full screen.
public struct PlayerTracker: Sendable {
  public static let minimumWidth = 320.0
  public static let minimumHeight = 180.0

  public let owner: Int
  public private(set) var player: Int
  /// Windows that were there before, so they cannot be the player's full screen window.
  private var known: Set<Int>
  /// Seen for the first time in the last call of `remember`. Not known yet: it may be the full screen window, because
  /// Safari shows it together with the old one for a moment.
  private var recent: Set<Int> = []
  /// The full screen window now used instead of `player`. It never becomes a known one while it exists.
  private var standIn: Int?

  /// - Parameter existing: every window that exists now, including those off screen.
  public init(player: WindowSnapshot, existing: Set<Int>) {
    owner = player.owner
    self.player = player.id
    known = existing
  }

  /// Call every few seconds while the player is visible, so windows opened later can be told apart from old ones.
  /// Entering full screen has to take less time than there is between two calls.
  public mutating func remember(existing: Set<Int>) {
    if let standIn, !existing.contains(standIn) { self.standIn = nil }
    let candidates = existing.subtracting([standIn].compactMap { $0 })
    known = candidates.intersection(known.union(recent))
    recent = candidates.subtracting(known)
  }

  /// - Parameters:
  ///   - onScreen: windows on the current Space.
  ///   - screens: frames of all displays.
  ///   - existing: every window that exists, also off screen. Only read when the player is not visible, because it is slow to get.
  /// - Returns: the window to blur, or nil when the player is closed, minimised, hidden or on another Space.
  public mutating func locate(onScreen: [WindowSnapshot], screens: [Rect], existing: () -> Set<Int>) -> WindowSnapshot? {
    if let current = onScreen.first(where: { $0.id == player }) { return current }
    let newcomers = onScreen.filter { $0.owner == owner && !known.contains($0.id) && Self.canPlay($0) }
    guard let newcomer = newcomers.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else { return nil }
    let all = existing()
    if !all.contains(player) {
      player = newcomer.id
      known = all
      recent = []
      standIn = nil
      return newcomer
    }
    // The player still exists but is off screen. Only a full screen window can be standing in for it.
    guard screens.contains(where: { newcomer.frame.width >= $0.width && newcomer.frame.height >= $0.height * 0.85 }) else { return nil }
    standIn = newcomer.id
    return newcomer
  }

  /// The frontmost window under the area the user has drawn.
  public static func window(under area: Rect, in windows: [WindowSnapshot]) -> WindowSnapshot? {
    windows.first { canPlay($0) && $0.frame.contains(x: area.midX, y: area.midY) }
  }

  private static func canPlay(_ window: WindowSnapshot) -> Bool {
    window.isNormalLevel && window.frame.width >= minimumWidth && window.frame.height >= minimumHeight
  }
}
