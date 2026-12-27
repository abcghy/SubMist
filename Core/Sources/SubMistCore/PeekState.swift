/// What triggered a temporary subtitle peek.
public enum PeekSource: String, Hashable, Sendable {
  case hotKey
  case toolbar
}

/// Tracks active peek requests so the hotkey and hover toolbar never fight over the same flag.
public struct PeekState: Equatable, Sendable {
  public private(set) var sources: Set<PeekSource> = []

  public init() {}

  public var isPeeking: Bool { !sources.isEmpty }

  /// Starts peeking from `source`. Returns true when the overall `isPeeking` state changes.
  @discardableResult
  public mutating func begin(_ source: PeekSource) -> Bool {
    let before = isPeeking
    sources.insert(source)
    return isPeeking != before
  }

  /// Ends peeking from `source`. Returns true when the overall `isPeeking` state changes.
  @discardableResult
  public mutating func end(_ source: PeekSource) -> Bool {
    let before = isPeeking
    sources.remove(source)
    return isPeeking != before
  }

  /// Clears every active peek source. Returns true when peeking was active.
  @discardableResult
  public mutating func clear() -> Bool {
    guard isPeeking else { return false }
    sources.removeAll()
    return true
  }
}

/// Critically damped spring matching SwiftUI's `.smooth(duration:)` curve.
/// Supports mid-flight retargeting while keeping current position and velocity.
public struct SmoothSpring: Equatable, Sendable {
  /// Design spec: hold to peek uses `.smooth(duration: 0.20)`.
  public static let peekDuration = 0.20
  /// Design spec: release to close uses `.smooth(duration: 0.34)`.
  public static let closeDuration = 0.34
  /// Design spec: hover hint border and adjust-mode blur transition use `.smooth(duration: 0.30)`.
  public static let hintDuration = 0.30
  public static let adjustDuration = 0.30
  /// Design spec: selection-to-blur transition blur fade uses `.smooth(duration: 0.45)`.
  public static let selectionBlurDuration = 0.45

  public private(set) var value: Double
  public private(set) var velocity: Double = 0
  public private(set) var target: Double
  public private(set) var duration: Double = Self.closeDuration

  public init(value: Double = 1) {
    self.value = value
    target = value
  }

  public var clampedValue: Double { max(0, min(1, value)) }

  public var isSettled: Bool { value == target && velocity == 0 }

  public mutating func setTarget(_ newTarget: Double, duration: Double, reducedMotion: Bool) {
    if reducedMotion || duration <= 0 {
      snap(to: newTarget)
      return
    }
    target = newTarget
    self.duration = duration
  }

  public mutating func snap(to newTarget: Double) {
    value = newTarget
    target = newTarget
    velocity = 0
  }

  /// Advances the spring by `dt` seconds using the closed-form critically damped solution.
  public mutating func step(dt: Double) {
    guard !isSettled, dt > 0 else { return }
    let omega = 2 * Double.pi / duration
    let y0 = value - target
    let c2 = velocity + omega * y0
    let decay = Self.negExp(omega * dt)
    let linear = y0 + c2 * dt
    value = target + linear * decay
    velocity = (c2 - omega * linear) * decay
    if abs(value - target) < 0.001 && abs(velocity) < 0.01 {
      value = target
      velocity = 0
    }
  }

  /// Computes `e^(-u)` for `u >= 0` using pure Swift so Core needs no platform or C math imports.
  private static func negExp(_ u: Double) -> Double {
    guard u > 0 else { return 1 }
    guard u < 45 else { return 0 }
    let ln2 = 0.6931471805599453
    let k = Int((u / ln2).rounded())
    let x = -(u - Double(k) * ln2)
    // |x| <= ln(2)/2 ≈ 0.347, so an 11th-order Horner polynomial is accurate to < 1e-14.
    var p = 1.0
    for n in stride(from: 11, through: 1, by: -1) {
      p = 1 + p * x / Double(n)
    }
    return Double(sign: .plus, exponent: -k, significand: p)
  }
}
