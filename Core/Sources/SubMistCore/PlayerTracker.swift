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

  // Safari keeps both windows alive after exit. The off-screen list isn't in stacking order,
  // so use the frontmost window sliding in behind the stationary full screen player.
  private struct SafariReturn: Sendable {
    let initialX: [Int: Double]
    let display: Rect
    var returningID: Int?
    var remainingSamples = 0

    mutating func observe(_ behind: ArraySlice<WindowSnapshot>, owner: Int) {
      guard let window = front(in: behind, owner: owner), let startX = initialX[window.id],
        initialX.count == 1 || window.frame.x != startX || returningID == window.id
      else {
        returningID = nil
        remainingSamples = 0
        return
      }
      returningID = window.id
      // Allow one empty sample between Spaces, but never adopt a window on a later visit.
      remainingSamples = 2
    }

    func front(in windows: ArraySlice<WindowSnapshot>, owner: Int) -> WindowSnapshot? {
      windows.first { $0.owner == owner && canPlay($0) && display.overlaps($0.frame) }
    }
  }
  private var safariReturn: SafariReturn?

  /// - Parameters:
  ///   - existing: every window that exists now, including those off screen.
  ///   - screens: frames of all displays at selection time.
  ///   - safariOffScreen: Safari's off-screen windows when drawing in full screen.
  public init(player: WindowSnapshot, existing: Set<Int>, screens: [Rect] = [], safariOffScreen: [WindowSnapshot] = []) {
    owner = player.owner
    self.player = player.id
    known = existing
    guard screens.contains(player.frame) else { return }
    var initialX: [Int: Double] = [:]
    for window in safariOffScreen
    where window.owner == player.owner && existing.contains(window.id) && Self.canPlay(window)
      && player.frame.overlaps(window.frame) && window.frame != player.frame
    {
      initialX[window.id] = window.frame.x
    }
    if !initialX.isEmpty { safariReturn = SafariReturn(initialX: initialX, display: player.frame) }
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
      if let candidate = safariReturn {
        // Native Safari full screen can have a separate toolbar across the top of the display.
        let hasToolbar = onScreen[..<index].contains {
          $0.owner == owner && $0.isNormalLevel && $0.frame.x == current.frame.x && $0.frame.y == current.frame.y
            && $0.frame.width == current.frame.width && $0.frame.height < Self.minimumHeight
        }
        if current.frame != candidate.display || !screens.contains(candidate.display) || hasToolbar {
          safariReturn = nil
        } else {
          safariReturn?.observe(onScreen.dropFirst(index + 1), owner: owner)
        }
      }
      return current
    }
    if let candidate = safariReturn, candidate.remainingSamples > 0 {
      let front = candidate.front(in: onScreen[...], owner: owner)
      if front != nil || candidate.remainingSamples == 1 { safariReturn?.returningID = nil }
      safariReturn?.remainingSamples = front == nil ? candidate.remainingSamples - 1 : 0
      if let front, front.id == candidate.returningID, screens.contains(candidate.display), existing().contains(player) {
        // Safari can reuse the same full screen window on the next visit.
        standIn = player
        known.remove(player)
        player = front.id
        safariReturn = nil
        return front
      }
    }
    let newcomers = onScreen.filter { $0.owner == owner && !known.contains($0.id) && Self.canPlay($0) }
    guard let newcomer = newcomers.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else { return nil }
    let all = existing()
    if !all.contains(player) {
      // Closing a full screen window can reveal an unrelated desktop window.
      guard safariReturn == nil else { return nil }
      player = newcomer.id
      known = all
      recent = []
      standIn = nil
      return newcomer
    }
    // The player still exists but is off screen. Only a full screen window can be standing in for it.
    guard screens.contains(where: { newcomer.frame.width >= $0.width && newcomer.frame.height >= $0.height * 0.85 }) else { return nil }
    safariReturn = nil
    standIn = newcomer.id
    return newcomer
  }

  /// The frontmost window under the area the user has drawn.
  public static func window(under area: Rect, in windows: [WindowSnapshot]) -> WindowSnapshot? {
    windows.first { canPlay($0) && $0.frame.contains(x: area.midX, y: area.midY) }
  }

  public static func frontPlayer(owner: Int, in windows: [WindowSnapshot]) -> WindowSnapshot? {
    windows.first { $0.owner == owner && canPlay($0) }
  }

  /// Picks which window to scan when the user triggers subtitle detection.
  /// Handles cases where SubMist itself became frontmost (for example via the menu bar or permission guide).
  public static func detectionTarget(
    preferredWindowID: Int? = nil, preferredOwner: Int? = nil, ownOwner: Int, in windows: [WindowSnapshot]
  ) -> WindowSnapshot? {
    if let preferredWindowID, let exact = windows.first(where: { $0.id == preferredWindowID && canPlay($0) }) {
      return exact
    }
    if let preferredOwner, let owned = frontPlayer(owner: preferredOwner, in: windows) {
      return owned
    }
    return windows.first { $0.owner != ownOwner && canPlay($0) }
  }

  /// A browser reports its front tab even when that window is too small to play video.
  public static func frontBrowserPlayer(owner: Int, in windows: [WindowSnapshot]) -> WindowSnapshot? {
    var browser = windows.lazy.filter { $0.owner == owner && $0.isNormalLevel }.makeIterator()
    guard let front = browser.next() else { return nil }
    if canPlay(front) { return front }
    // Native full screen can place a separate toolbar directly ahead of its window.
    guard front.frame.height < minimumHeight, let player = browser.next(), canPlay(player),
      front.frame.x == player.frame.x, front.frame.width == player.frame.width
    else { return nil }
    return player
  }

  private static func canPlay(_ window: WindowSnapshot) -> Bool {
    window.isNormalLevel && window.frame.width >= minimumWidth && window.frame.height >= minimumHeight
  }
}
