/// One independently interruptible capsule or style card.
public struct ToolbarMotion: Sendable, Equatable {
  public enum Kind: Sendable { case capsule, popover }

  public let kind: Kind
  public private(set) var spring = SpringValue()
  private var delay = 0.0

  public init(_ kind: Kind = .capsule) { self.kind = kind }

  public var isSettled: Bool { delay == 0 && spring.isSettled }
  public var opacity: Double {
    min(1, max(0, spring.value * (kind == .popover ? 1.3 : 1.25) - 0.1))
  }
  public func offsetY(side: ToolbarSide) -> Double {
    let distance = kind == .popover ? 10.0 : 24.0
    switch side {
    case .above: return (1 - spring.value) * distance
    case .below: return -(1 - spring.value) * distance
    case .inside: return 0
    }
  }

  /// The middle capsule stays on its vertical axis even when the outer widths differ.
  public func frame(resting: Rect, pivotX: Double, side: ToolbarSide) -> Rect {
    let dx = (spring.value - 1) * (resting.midX - pivotX) * 0.35
    return Rect(x: resting.x + dx, y: resting.y + offsetY(side: side), width: resting.width, height: resting.height)
  }

  public mutating func present(_ visible: Bool, index: Int = 0, swapping: Bool = false, immediate: Bool = false) {
    // Only stagger a fresh entrance. A reversal must preserve velocity without pausing.
    delay =
      visible && !immediate && spring.isSettled && spring.value == 0
      ? Double(index) * 0.025 + (swapping ? 0.07 : 0) : 0
    let duration = kind == .popover ? (visible ? 0.36 : 0.22) : (visible ? 0.42 : 0.26)
    spring.setTarget(visible ? 1 : 0, duration: duration, bounce: visible ? (kind == .popover ? 0.16 : 0.20) : 0, reducedMotion: immediate)
  }

  public mutating func step(dt: Double) {
    guard dt > 0 else { return }
    let waiting = min(dt, delay)
    delay -= waiting
    spring.step(dt: dt - waiting)
  }
}
