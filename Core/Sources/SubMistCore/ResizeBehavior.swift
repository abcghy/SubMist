public enum ResizeBehavior: String, Codable, CaseIterable, Sendable {
  case proportional, keepSize, redetect

  public func resolve(_ area: RelativeArea, reference: Size, in window: Rect) -> Rect {
    let scaled = area.resolved(in: window)
    guard self == .keepSize else { return scaled.clamped(within: window) }
    let width = reference.width * area.width
    let height = reference.height * area.height
    let bottom = reference.height * (1 - area.y - area.height)
    return Rect(x: scaled.midX - width / 2, y: window.maxY - bottom - height, width: width, height: height)
      .clamped(within: window)
  }
}

extension Rect {
  public var size: Size { Size(width: width, height: height) }
}

/// Compare against the start of a drag, since adjacent samples can differ by just one point.
public struct ResizeDetection: Sendable {
  private var baseline: Size?
  private var deadline: Double?

  public init() {}

  public mutating func shouldDetect(from old: Size, to new: Size, now: Double) -> Bool {
    if old != new {
      baseline = baseline ?? old
      deadline = now + 0.6
    }
    guard let baseline, let deadline, now >= deadline else { return false }
    self = Self()
    return abs(new.width - baseline.width) >= 16 || abs(new.height - baseline.height) >= 16
  }
}
