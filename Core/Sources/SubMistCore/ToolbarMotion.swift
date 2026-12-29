/// One independently interruptible capsule or style card.
public struct ToolbarMotion: Sendable, Equatable {
  public enum Kind: Sendable { case capsule, popover }

  /// Share of a capsule's distance from the middle capsule that it starts gathered in by.
  public static let spread = 0.35
  public static let capsuleTravel = 24.0
  public static let popoverTravel = 10.0
  /// Highest spring value a reversal can reach; windows leave room for travel up to here.
  public static let maxOvershoot = 1.15

  public let kind: Kind
  public var timing: ToolbarMotionTiming
  public private(set) var spring = SpringValue()
  private var delay = 0.0

  public init(_ kind: Kind = .capsule, timing: ToolbarMotionTiming = .snappy) {
    self.kind = kind
    self.timing = timing
  }

  public var isSettled: Bool { delay == 0 && spring.isSettled }
  /// Shows from the second frame of an entrance. Stays below the spring's settle threshold at the end of an exit,
  /// so snapping to rest never pops.
  public var opacity: Double {
    min(1, max(0, spring.value * 1.5 - 0.04))
  }
  public func offsetY(side: ToolbarSide) -> Double {
    let distance = kind == .popover ? Self.popoverTravel : Self.capsuleTravel
    let travel = (1 - clampedValue) * distance
    switch side {
    case .above: return travel
    case .below: return -travel
    case .inside: return 0
    }
  }

  /// Horizontal shift away from rest. The middle capsule stays on its vertical axis even when the outer widths differ.
  public func offsetX(resting: Rect, pivotX: Double) -> Double {
    (clampedValue - 1) * (resting.midX - pivotX) * Self.spread
  }

  public func frame(resting: Rect, pivotX: Double, side: ToolbarSide) -> Rect {
    Rect(
      x: resting.x + offsetX(resting: resting, pivotX: pivotX), y: resting.y + offsetY(side: side), width: resting.width,
      height: resting.height)
  }

  /// Largest horizontal shift `frame` can produce, so a fixed window can hold the whole path.
  public static func horizontalTravel(resting: Rect, pivotX: Double) -> Double {
    abs(resting.midX - pivotX) * spread * maxOvershoot
  }

  private var clampedValue: Double { min(Self.maxOvershoot, max(1 - Self.maxOvershoot, spring.value)) }

  public mutating func present(_ visible: Bool, index: Int = 0, swapping: Bool = false, immediate: Bool = false) {
    // Only stagger a fresh entrance. A reversal must preserve velocity without pausing.
    delay =
      visible && !immediate && spring.isSettled && spring.value == 0
      ? Double(index) * timing.stagger + (swapping ? timing.swapDelay : 0) : 0
    let duration: Double
    let bounce: Double
    switch (kind, visible) {
    case (.capsule, true): (duration, bounce) = (timing.enterDuration, timing.enterBounce)
    case (.capsule, false): (duration, bounce) = (timing.exitDuration, 0)
    case (.popover, true): (duration, bounce) = (timing.popoverEnterDuration, timing.popoverEnterBounce)
    case (.popover, false): (duration, bounce) = (timing.popoverExitDuration, 0)
    }
    spring.setTarget(visible ? 1 : 0, duration: duration, bounce: bounce, reducedMotion: immediate)
  }

  public mutating func step(dt: Double) {
    guard dt > 0 else { return }
    let waiting = min(dt, delay)
    delay -= waiting
    spring.step(dt: dt - waiting)
  }
}
