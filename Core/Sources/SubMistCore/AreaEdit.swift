/// Which edges a drag moves. No edges means the whole area moves.
public struct AreaEdges: OptionSet, Hashable, Sendable {
  public let rawValue: Int
  public init(rawValue: Int) { self.rawValue = rawValue }
  public static let left = AreaEdges(rawValue: 1)
  public static let right = AreaEdges(rawValue: 2)
  public static let top = AreaEdges(rawValue: 4)
  public static let bottom = AreaEdges(rawValue: 8)
}

/// Outcome of an interactive drag gesture in adjust mode.
public struct DragResult: Equatable, Sendable {
  public var rect: Rect
  public var snappedCenterX: Bool

  public init(rect: Rect, snappedCenterX: Bool) {
    self.rect = rect
    self.snappedCenterX = snappedCenterX
  }
}

extension Rect {
  /// Minimum size for a newly drawn selection (design spec: 80 × 24).
  public static let minimumDrawWidth = 80.0
  public static let minimumDrawHeight = 24.0
  /// Minimum size for resizing the blur bar (design spec: 160 × 36).
  public static let minimumAreaWidth = 160.0
  public static let minimumAreaHeight = 36.0
  /// Snap threshold to the horizontal center of the player window (design spec: 8 pt).
  public static let centerSnapThreshold = 8.0
  /// Resistance applied when moving past the player bounds (design spec: 0.25).
  public static let rubberBandFactor = 0.25

  /// The area between two corners of a drag, or nil when it is too small to be intended.
  public init?(draggedFrom x0: Double, _ y0: Double, to x1: Double, _ y1: Double) {
    self.init(x: min(x0, x1), y: min(y0, y1), width: abs(x1 - x0), height: abs(y1 - y0))
    guard width >= Self.minimumDrawWidth, height >= Self.minimumDrawHeight else { return nil }
  }

  /// The edges within `reach` of a point.
  public func edges(nearX px: Double, y py: Double, reach: Double) -> AreaEdges {
    var edges: AreaEdges = []
    if abs(px - x) <= reach { edges.insert(.left) } else if abs(px - (x + width)) <= reach { edges.insert(.right) }
    if abs(py - y) <= reach { edges.insert(.top) } else if abs(py - (y + height)) <= reach { edges.insert(.bottom) }
    return edges
  }

  /// Hit-tests the four corners (`cornerReach` half-size, default 28 × 28) with priority over the four sides (`edgeReach` half-thickness, default 20).
  public func handleEdges(at point: Point, edgeReach: Double = 10, cornerReach: Double = 14) -> AreaEdges {
    let corners: [(Point, AreaEdges)] = [
      (Point(x: x, y: y), [.left, .top]),
      (Point(x: maxX, y: y), [.right, .top]),
      (Point(x: x, y: maxY), [.left, .bottom]),
      (Point(x: maxX, y: maxY), [.right, .bottom]),
    ]
    for (corner, edges) in corners {
      if abs(point.x - corner.x) <= cornerReach && abs(point.y - corner.y) <= cornerReach {
        return edges
      }
    }
    var edges: AreaEdges = []
    if point.y >= y - edgeReach && point.y <= maxY + edgeReach {
      if abs(point.x - x) <= edgeReach {
        edges.insert(.left)
      } else if abs(point.x - maxX) <= edgeReach {
        edges.insert(.right)
      }
    }
    if edges.isEmpty && point.x >= x - edgeReach && point.x <= maxX + edgeReach {
      if abs(point.y - y) <= edgeReach {
        edges.insert(.top)
      } else if abs(point.y - maxY) <= edgeReach {
        edges.insert(.bottom)
      }
    }
    return edges
  }

  /// This area after dragging `edges` by an offset, kept inside `bounds` and above the minimum size.
  public func dragged(_ edges: AreaEdges, dx: Double, dy: Double, within bounds: Rect) -> Rect {
    func clamp(_ v: Double, _ low: Double, _ high: Double) -> Double { max(low, min(v, max(low, high))) }
    let minW = min(Self.minimumAreaWidth, bounds.width)
    let minH = min(Self.minimumAreaHeight, bounds.height)
    let right = x + width
    let bottom = y + height
    let maxX = bounds.x + bounds.width
    let maxY = bounds.y + bounds.height
    if edges.isEmpty {
      return Rect(x: clamp(x + dx, bounds.x, maxX - width), y: clamp(y + dy, bounds.y, maxY - height), width: width, height: height)
    }
    var result = self
    if edges.contains(.left) {
      result.x = clamp(x + dx, bounds.x, right - minW)
      result.width = right - result.x
    } else if edges.contains(.right) {
      result.width = clamp(right + dx, x + minW, maxX) - x
    }
    if edges.contains(.top) {
      result.y = clamp(y + dy, bounds.y, bottom - minH)
      result.height = bottom - result.y
    } else if edges.contains(.bottom) {
      result.height = clamp(bottom + dy, y + minH, maxY) - y
    }
    return result
  }

  /// Interactive adjust-mode drag: supports center snapping and rubber-band overdrag when moving, and clamped resizing on edges/corners.
  public func draggedWithFeedback(
    _ edges: AreaEdges, dx: Double, dy: Double, within bounds: Rect, snapThreshold: Double = Rect.centerSnapThreshold,
    rubberBand: Double = Rect.rubberBandFactor
  ) -> DragResult {
    guard edges.isEmpty else {
      return DragResult(rect: dragged(edges, dx: dx, dy: dy, within: bounds), snappedCenterX: false)
    }
    func resist(_ value: Double, _ low: Double, _ high: Double) -> Double {
      let upper = max(low, high)
      if value < low { return low + (value - low) * rubberBand }
      if value > upper { return upper + (value - upper) * rubberBand }
      return value
    }
    var candidateX = x + dx
    var snapped = false
    if snapThreshold > 0, abs((candidateX + width / 2) - bounds.midX) <= snapThreshold {
      candidateX = bounds.midX - width / 2
      snapped = true
    }
    let rx = resist(candidateX, bounds.x, bounds.maxX - width)
    let ry = resist(y + dy, bounds.y, bounds.maxY - height)
    return DragResult(rect: Rect(x: rx, y: ry, width: width, height: height), snappedCenterX: snapped)
  }

  /// Clamps this area inside `bounds` (used when bouncing back after rubber-band overdrag).
  public func clamped(within bounds: Rect) -> Rect {
    let w = min(width, bounds.width)
    let h = min(height, bounds.height)
    let clampedX = max(bounds.x, min(x, max(bounds.x, bounds.maxX - w)))
    let clampedY = max(bounds.y, min(y, max(bounds.y, bounds.maxY - h)))
    return Rect(x: clampedX, y: clampedY, width: w, height: h)
  }

  /// Nudges this area by keyboard arrow steps inside `bounds` without center snapping.
  public func nudged(dx: Double, dy: Double, within bounds: Rect) -> Rect {
    dragged([], dx: dx, dy: dy, within: bounds)
  }
}
