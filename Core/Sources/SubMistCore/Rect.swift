/// A 2D point in screen points, origin at the top left.
public struct Point: Equatable, Hashable, Codable, Sendable {
  public var x, y: Double

  public init(x: Double, y: Double) {
    self.x = x
    self.y = y
  }

  public func distance(to other: Point) -> Double {
    let dx = x - other.x
    let dy = y - other.y
    return (dx * dx + dy * dy).squareRoot()
  }
}

/// A 2D size in screen points.
public struct Size: Equatable, Hashable, Codable, Sendable {
  public var width, height: Double

  public init(width: Double, height: Double) {
    self.width = width
    self.height = height
  }
}

/// A rectangle in screen points, origin at the top left. Core has its own type so it needs no platform framework.
public struct Rect: Equatable, Hashable, Codable, Sendable {
  public static let zero = Rect(x: 0, y: 0, width: 0, height: 0)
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

  public var maxX: Double { x + width }
  public var maxY: Double { y + height }
  public var midX: Double { x + width / 2 }
  public var midY: Double { y + height / 2 }

  /// The smallest rectangle on whole points that holds this one. Windows cannot sit between points, which would leave a thin uncovered line.
  public var roundedOut: Rect {
    let left = x.rounded(.down)
    let top = y.rounded(.down)
    return Rect(x: left, y: top, width: (x + width).rounded(.up) - left, height: (y + height).rounded(.up) - top)
  }

  public func expanded(by margin: Double) -> Rect {
    Rect(x: x - margin, y: y - margin, width: width + margin * 2, height: height + margin * 2)
  }

  public func contains(x px: Double, y py: Double) -> Bool {
    px >= x && px < x + width && py >= y && py < y + height
  }

  public func contains(_ point: Point) -> Bool {
    contains(x: point.x, y: point.y)
  }
}

/// A position inside a window, as fractions of its size, so it follows the window when it moves.
public struct RelativeArea: Equatable, Codable, Sendable {
  /// Design spec default position: centered horizontally, 62.5% wide, 7.4% tall, 12.2% from the bottom edge.
  public static let defaultPosition = RelativeArea(x: 0.1875, y: 1.0 - 0.122 - 0.074, width: 0.625, height: 0.074)

  public var x, y, width, height: Double

  public init(x: Double, y: Double, width: Double, height: Double) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
  }

  public init(_ area: Rect, in window: Rect) {
    x = (area.x - window.x) / window.width
    y = (area.y - window.y) / window.height
    width = area.width / window.width
    height = area.height / window.height
  }

  public func resolved(in window: Rect) -> Rect {
    Rect(x: window.x + x * window.width, y: window.y + y * window.height, width: width * window.width, height: height * window.height)
  }

  /// Resolves `defaultPosition` inside `window`, respecting the blur bar's minimum size when the window permits.
  public static func defaultArea(in window: Rect) -> Rect {
    let raw = defaultPosition.resolved(in: window)
    let w = min(window.width, max(raw.width, min(Rect.minimumAreaWidth, window.width)))
    let h = min(window.height, max(raw.height, min(Rect.minimumAreaHeight, window.height)))
    let x = window.midX - w / 2
    let bottomMargin = window.height * 0.122
    let y = max(window.y, min(window.maxY - h, window.maxY - bottomMargin - h))
    return Rect(x: x, y: y, width: w, height: h)
  }
}
