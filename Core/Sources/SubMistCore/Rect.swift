/// A rectangle in screen points, origin at the top left. Core has its own type so it needs no platform framework.
public struct Rect: Equatable, Hashable, Codable, Sendable {
  public var x, y, width, height: Double

  public init(x: Double, y: Double, width: Double, height: Double) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
  }

  /// Rectangles that only share an edge do not overlap.
  public func overlaps(_ other: Rect) -> Bool {
    x < other.x + other.width && other.x < x + width && y < other.y + other.height && other.y < y + height
  }

  public var midX: Double { x + width / 2 }
  public var midY: Double { y + height / 2 }

  /// The smallest rectangle on whole points that holds this one. Windows cannot sit between points, which would leave a thin uncovered line.
  public var roundedOut: Rect {
    let left = x.rounded(.down)
    let top = y.rounded(.down)
    return Rect(x: left, y: top, width: (x + width).rounded(.up) - left, height: (y + height).rounded(.up) - top)
  }

  public func contains(x px: Double, y py: Double) -> Bool {
    px >= x && px < x + width && py >= y && py < y + height
  }
}

/// A position inside a window, as fractions of its size, so it follows the window when it moves.
public struct RelativeArea: Equatable, Codable, Sendable {
  public var x, y, width, height: Double

  public init(_ area: Rect, in window: Rect) {
    x = (area.x - window.x) / window.width
    y = (area.y - window.y) / window.height
    width = area.width / window.width
    height = area.height / window.height
  }

  public func resolved(in window: Rect) -> Rect {
    Rect(x: window.x + x * window.width, y: window.y + y * window.height, width: width * window.width, height: height * window.height)
  }
}
