import AppKit
import SubMistCore

/// Reads the window list. Positions and order need no system permission.
enum WindowList {
  /// Front to back, current Space only.
  static func onScreen() -> [WindowSnapshot] {
    read([.optionOnScreenOnly, .excludeDesktopElements]).compactMap(snapshot)
  }

  static func initialWindows(safariOwner: Int?) -> (ids: Set<Int>, safariOffScreen: [WindowSnapshot]) {
    let all = read(.optionAll)
    let ids = Set(all.compactMap { $0[kCGWindowNumber] as? Int })
    guard let owner = safariOwner else { return (ids, []) }
    let offScreen = all.compactMap { info -> WindowSnapshot? in
      guard info[kCGWindowOwnerPID] as? Int == owner, info[kCGWindowIsOnscreen] as? Bool != true else { return nil }
      return snapshot(info)
    }
    return (ids, offScreen)
  }

  private static func snapshot(_ info: [CFString: Any]) -> WindowSnapshot? {
    guard let id = info[kCGWindowNumber] as? Int, let owner = info[kCGWindowOwnerPID] as? Int, let layer = info[kCGWindowLayer] as? Int,
      let bounds = info[kCGWindowBounds] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds)
    else { return nil }
    return WindowSnapshot(
      id: id, owner: owner, frame: Rect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height), isNormalLevel: layer == 0
    )
  }

  /// Every window that exists, including minimised ones and those on other Spaces. Slower than `onScreen`.
  static func existingIDs() -> Set<Int> {
    Set(read(.optionAll).compactMap { $0[kCGWindowNumber] as? Int })
  }

  private static func read(_ options: CGWindowListOption) -> [[CFString: Any]] {
    CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[CFString: Any]] ?? []
  }
}
