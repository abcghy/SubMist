import AppKit
import SubMistCore

/// AppKit measures from the bottom left of the main display, the window list and Core from its top left.
@MainActor
extension Rect {
  private static var mainHeight: Double { Double(NSScreen.screens.first?.frame.height ?? 0) }

  init(appKit r: NSRect) {
    self.init(x: r.minX, y: Self.mainHeight - r.maxY, width: r.width, height: r.height)
  }

  var appKit: NSRect {
    NSRect(x: x, y: Self.mainHeight - y - height, width: width, height: height)
  }
}
