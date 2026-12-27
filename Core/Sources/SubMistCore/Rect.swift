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
}
