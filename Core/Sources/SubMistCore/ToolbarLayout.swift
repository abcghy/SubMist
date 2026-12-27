/// Which side of the blur bar the floating toolbar is placed on.
public enum ToolbarSide: Equatable, Sendable {
  case above
  case below
  case inside
}

/// Computed screen rectangle and side for a floating toolbar relative to the blur bar.
public struct ToolbarLayout: Equatable, Sendable {
  public static let gap = 10.0
  public static let toolbarHeight = 44.0
  public static let screenMargin = 12.0
  /// Design spec: switch from above to below when the blur bar is within 66 pt of the screen top.
  public static let topThreshold = 66.0
  /// Design spec: avoid overlapping the bottom 96 pt player controls when placing below.
  public static let bottomReserved = 96.0
  /// Design spec: inset from the blur bar's top edge when neither above nor below fits.
  public static let insideTopInset = 8.0
  public static let popoverGap = 10.0

  public var frame: Rect
  public var side: ToolbarSide

  public init(frame: Rect, side: ToolbarSide) {
    self.frame = frame
    self.side = side
  }

  /// Places a toolbar of `toolbarSize` around `bar` inside `screen`, following `anchorX` (or centered on `bar` when nil).
  /// Never exceeds `bar`'s horizontal ends when `bar` is wider, centers on `bar` when narrower, and stays at least `12` pt from screen edges.
  public static func compute(
    bar: Rect, toolbarSize: Size, screen: Rect, playerBounds: Rect? = nil, anchorX: Double? = nil
  ) -> ToolbarLayout {
    func clamp(_ v: Double, _ low: Double, _ high: Double) -> Double {
      max(low, min(v, max(low, high)))
    }

    let center = anchorX ?? bar.midX
    let rawX: Double
    if bar.width >= toolbarSize.width {
      rawX = clamp(center - toolbarSize.width / 2, bar.x, bar.maxX - toolbarSize.width)
    } else {
      rawX = bar.midX - toolbarSize.width / 2
    }
    let x = clamp(rawX, screen.x + screenMargin, screen.maxX - screenMargin - toolbarSize.width)

    let neededTop = max(topThreshold, toolbarSize.height + gap + screenMargin)
    let side: ToolbarSide
    let y: Double
    if bar.y - screen.y >= neededTop {
      side = .above
      y = bar.y - gap - toolbarSize.height
    } else {
      let belowY = bar.maxY + gap
      let belowBottom = belowY + toolbarSize.height
      let controlZoneTop = (playerBounds ?? screen).maxY - bottomReserved
      if belowBottom <= screen.maxY - screenMargin && belowBottom <= controlZoneTop {
        side = .below
        y = belowY
      } else {
        side = .inside
        y = clamp(bar.y + insideTopInset, screen.y + screenMargin, screen.maxY - screenMargin - toolbarSize.height)
      }
    }

    return ToolbarLayout(frame: Rect(x: x, y: y, width: toolbarSize.width, height: toolbarSize.height), side: side)
  }

  /// Places the style popover relative to `toolbar` and the Style button's horizontal center, keeping it inside `screen`.
  public static func popoverFrame(
    size: Size, toolbar: ToolbarLayout, anchorButtonCenterX: Double, screen: Rect
  ) -> (frame: Rect, opensBelow: Bool) {
    func clamp(_ v: Double, _ low: Double, _ high: Double) -> Double {
      max(low, min(v, max(low, high)))
    }
    let x = clamp(anchorButtonCenterX - size.width / 2, screen.x + screenMargin, screen.maxX - screenMargin - size.width)
    let aboveY = toolbar.frame.y - popoverGap - size.height
    let belowY = toolbar.frame.maxY + popoverGap
    let fitsAbove = aboveY >= screen.y + screenMargin
    let fitsBelow = belowY + size.height <= screen.maxY - screenMargin

    let opensBelow: Bool
    let rawY: Double
    if toolbar.side == .above {
      if fitsAbove || !fitsBelow {
        opensBelow = false
        rawY = aboveY
      } else {
        opensBelow = true
        rawY = belowY
      }
    } else {
      if fitsBelow || !fitsAbove {
        opensBelow = true
        rawY = belowY
      } else {
        opensBelow = false
        rawY = aboveY
      }
    }
    let y = clamp(rawY, screen.y + screenMargin, screen.maxY - screenMargin - size.height)
    return (Rect(x: x, y: y, width: size.width, height: size.height), opensBelow)
  }

  /// Places the size readout pill to the bottom-right of `pointer` (design spec: +14, +16), clamped inside `screen`.
  public static func sizeChipOrigin(
    pointer: Point, chipSize: Size, screen: Rect, offsetX: Double = 14, offsetY: Double = 16
  ) -> Point {
    let x = max(screen.x + screenMargin, min(pointer.x + offsetX, screen.maxX - screenMargin - chipSize.width))
    let y = max(screen.y + screenMargin, min(pointer.y + offsetY, screen.maxY - screenMargin - chipSize.height))
    return Point(x: x, y: y)
  }
}

/// Damped spring matching SwiftUI's `.spring(duration:bounce:)` for AppKit-driven animations (corner radius, bounce-back).
public struct SpringValue: Equatable, Sendable {
  public private(set) var value: Double
  public private(set) var velocity: Double = 0
  public private(set) var target: Double
  public private(set) var duration: Double = 0.40
  public private(set) var bounce: Double = 0.0

  public init(value: Double = 0) {
    self.value = value
    target = value
  }

  public var isSettled: Bool { value == target && velocity == 0 }

  public mutating func setTarget(_ newTarget: Double, duration: Double, bounce: Double, reducedMotion: Bool) {
    if reducedMotion || duration <= 0 {
      snap(to: newTarget)
      return
    }
    target = newTarget
    self.duration = duration
    self.bounce = max(-0.9, min(0.9, bounce))
  }

  public mutating func snap(to newTarget: Double) {
    value = newTarget
    target = newTarget
    velocity = 0
  }

  /// Advances the spring by `dt` seconds using sub-stepped semi-implicit Euler integration for stability.
  public mutating func step(dt: Double) {
    guard !isSettled, dt > 0 else { return }
    let omega = 2 * Double.pi / duration
    let stiffness = omega * omega
    let damping = 2 * omega * (1 - bounce)
    let subSteps = max(1, Int((dt / 0.002).rounded(.up)))
    let h = dt / Double(subSteps)
    for _ in 0..<subSteps {
      let accel = stiffness * (target - value) - damping * velocity
      velocity += accel * h
      value += velocity * h
    }
    if abs(value - target) < 0.01 && abs(velocity) < 0.05 {
      value = target
      velocity = 0
    }
  }
}
