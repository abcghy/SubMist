/// Where the hover toolbar sits horizontally over the blur bar.
public enum ToolbarAlignment: String, Codable, CaseIterable, Hashable, Sendable {
  /// Next to where the pointer came to rest, as in the design.
  case followPointer
  /// Centered on the blur bar, wherever the pointer rests.
  case center

  public static let `default` = ToolbarAlignment.followPointer

  /// The `anchorX` to hand to `ToolbarLayout.compute`; nil centers the toolbar on the bar.
  public func anchorX(pointerX: Double) -> Double? {
    switch self {
    case .followPointer: pointerX
    case .center: nil
    }
  }
}

/// How long the pointer has to rest on the blur bar before the hover toolbar appears.
public enum ToolbarHoverDelay: String, Codable, CaseIterable, Hashable, Sendable {
  case short
  case medium
  case long

  /// Shorter than the design's 0.40 s, which felt slow in use, yet long enough to cross the bar to the progress bar.
  public static let `default` = ToolbarHoverDelay.medium

  public var seconds: Double {
    switch self {
    case .short: 0.15
    case .medium: 0.25
    case .long: ToolbarHoverMachine.defaultShowDelay
    }
  }
}

/// How fast the hover toolbar and its style card slide in and out.
public enum ToolbarAnimationSpeed: String, Codable, CaseIterable, Hashable, Sendable {
  case snappy
  case standard
  case gentle

  public static let `default` = ToolbarAnimationSpeed.snappy

  public var timing: ToolbarMotionTiming {
    switch self {
    case .snappy: .snappy
    case .standard: .standard
    case .gentle: .gentle
    }
  }
}

/// Springs and staggering for one animation speed. Opening springs, closing never bounces.
public struct ToolbarMotionTiming: Equatable, Sendable {
  public var enterDuration: Double
  public var enterBounce: Double
  public var exitDuration: Double
  /// Extra delay per capsule on a fresh entrance.
  public var stagger: Double
  /// Waits for the outgoing row when switching between the hover and adjust toolbars.
  public var swapDelay: Double
  public var popoverEnterDuration: Double
  public var popoverEnterBounce: Double
  public var popoverExitDuration: Double

  public init(
    enterDuration: Double, enterBounce: Double, exitDuration: Double, stagger: Double, swapDelay: Double,
    popoverEnterDuration: Double, popoverEnterBounce: Double, popoverExitDuration: Double
  ) {
    self.enterDuration = enterDuration
    self.enterBounce = enterBounce
    self.exitDuration = exitDuration
    self.stagger = stagger
    self.swapDelay = swapDelay
    self.popoverEnterDuration = popoverEnterDuration
    self.popoverEnterBounce = popoverEnterBounce
    self.popoverExitDuration = popoverExitDuration
  }

  public static let snappy = ToolbarMotionTiming(
    enterDuration: 0.26, enterBounce: 0.14, exitDuration: 0.17, stagger: 0.014, swapDelay: 0.05,
    popoverEnterDuration: 0.24, popoverEnterBounce: 0.10, popoverExitDuration: 0.16)
  public static let standard = ToolbarMotionTiming(
    enterDuration: 0.34, enterBounce: 0.17, exitDuration: 0.21, stagger: 0.020, swapDelay: 0.06,
    popoverEnterDuration: 0.30, popoverEnterBounce: 0.13, popoverExitDuration: 0.19)
  /// The original design's curves.
  public static let gentle = ToolbarMotionTiming(
    enterDuration: 0.42, enterBounce: 0.20, exitDuration: 0.26, stagger: 0.025, swapDelay: 0.07,
    popoverEnterDuration: 0.36, popoverEnterBounce: 0.16, popoverExitDuration: 0.22)
}

/// The user's hover toolbar settings, shared by every blur.
public struct ToolbarPreferences: Equatable, Sendable {
  public var alignment: ToolbarAlignment
  public var hoverDelay: ToolbarHoverDelay
  public var animationSpeed: ToolbarAnimationSpeed

  public init(
    alignment: ToolbarAlignment = .default, hoverDelay: ToolbarHoverDelay = .default,
    animationSpeed: ToolbarAnimationSpeed = .default
  ) {
    self.alignment = alignment
    self.hoverDelay = hoverDelay
    self.animationSpeed = animationSpeed
  }
}
