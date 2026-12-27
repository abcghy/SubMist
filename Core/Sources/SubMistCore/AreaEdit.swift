/// Which edges a drag moves. No edges means the whole area moves.
public struct AreaEdges: OptionSet, Sendable {
  public let rawValue: Int
  public init(rawValue: Int) { self.rawValue = rawValue }
  public static let left = AreaEdges(rawValue: 1)
  public static let right = AreaEdges(rawValue: 2)
  public static let top = AreaEdges(rawValue: 4)
  public static let bottom = AreaEdges(rawValue: 8)
}

extension Rect {
  public static let minimumAreaWidth = 60.0
  public static let minimumAreaHeight = 20.0

  /// The area between two corners of a drag, or nil when it is too small to be intended.
  public init?(draggedFrom x0: Double, _ y0: Double, to x1: Double, _ y1: Double) {
    self.init(x: min(x0, x1), y: min(y0, y1), width: abs(x1 - x0), height: abs(y1 - y0))
    guard width >= Self.minimumAreaWidth, height >= Self.minimumAreaHeight else { return nil }
  }

  /// The edges within `reach` of a point.
  public func edges(nearX px: Double, y py: Double, reach: Double) -> AreaEdges {
    var edges: AreaEdges = []
    if abs(px - x) <= reach { edges.insert(.left) } else if abs(px - (x + width)) <= reach { edges.insert(.right) }
    if abs(py - y) <= reach { edges.insert(.top) } else if abs(py - (y + height)) <= reach { edges.insert(.bottom) }
    return edges
  }

  /// This area after dragging `edges` by an offset, kept inside `bounds` and above the minimum size.
  public func dragged(_ edges: AreaEdges, dx: Double, dy: Double, within bounds: Rect) -> Rect {
    func clamp(_ v: Double, _ low: Double, _ high: Double) -> Double { max(low, min(v, max(low, high))) }
    let right = x + width
    let bottom = y + height
    let maxX = bounds.x + bounds.width
    let maxY = bounds.y + bounds.height
    if edges.isEmpty {
      return Rect(x: clamp(x + dx, bounds.x, maxX - width), y: clamp(y + dy, bounds.y, maxY - height), width: width, height: height)
    }
    var result = self
    if edges.contains(.left) {
      result.x = clamp(x + dx, bounds.x, right - Self.minimumAreaWidth)
      result.width = right - result.x
    } else if edges.contains(.right) {
      result.width = clamp(right + dx, x + Self.minimumAreaWidth, maxX) - x
    }
    if edges.contains(.top) {
      result.y = clamp(y + dy, bounds.y, bottom - Self.minimumAreaHeight)
      result.height = bottom - result.y
    } else if edges.contains(.bottom) {
      result.height = clamp(bottom + dy, y + Self.minimumAreaHeight, maxY) - y
    }
    return result
  }
}
