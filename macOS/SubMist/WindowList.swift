import AppKit
import SubMistCore

/// Reads the on-screen windows. Positions and order need no system permission.
enum WindowList {
  /// Front to back, current Space only.
  static func onScreen() -> [WindowSnapshot] {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[CFString: Any]] ?? []
    return list.compactMap { info in
      guard let id = info[kCGWindowNumber] as? Int, let layer = info[kCGWindowLayer] as? Int,
            let bounds = info[kCGWindowBounds] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
      return WindowSnapshot(id: id, frame: Rect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height), isNormalLevel: layer == 0)
    }
  }
}
