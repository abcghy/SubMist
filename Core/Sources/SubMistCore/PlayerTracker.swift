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

  // Safari keeps both windows alive after exit. Remember the window behind the full screen Space,
  // but require it to appear behind the stationary player during the exit animation.
  private var safariOriginal: WindowSnapshot?
  private var returning = false

  /// - Parameters:
  ///   - existing: every window that exists now, including those off screen.
  ///   - screens: frames of all displays at selection time.
  ///   - safariOffScreen: Safari's off-screen windows in front-to-back order when drawing in full screen.
  public init(player: WindowSnapshot, existing: Set<Int>, screens: [Rect] = [], safariOffScreen: [WindowSnapshot] = []) {
    owner = player.owner
    self.player = player.id
    known = existing
    guard screens.contains(player.frame) else { return }
    safariOriginal = safariOffScreen.first {
      $0.owner == player.owner && existing.contains($0.id) && Self.canPlay($0) && player.frame.overlaps($0.frame)
        && $0.frame != player.frame
    }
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
    if let index = onScreen.firstIndex(where: { $0.id == player }) {
      let current = onScreen[index]
      if let original = safariOriginal {
        let behind = onScreen.dropFirst(index + 1).first { $0.owner == owner && Self.canPlay($0) }
        returning = screens.contains(current.frame) && behind?.id == original.id
      }
      return current
    }
    if let original = safariOriginal {
      defer { returning = false }
      guard returning, onScreen.first(where: { $0.owner == owner && Self.canPlay($0) }) == original else { return nil }
      // Safari can reuse the same full screen window on the next visit.
      standIn = player
      known.remove(player)
      player = original.id
      safariOriginal = nil
      return original
    }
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
