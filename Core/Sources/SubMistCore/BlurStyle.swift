public enum BlurStyle: String, Codable, CaseIterable, Sendable {
  case glass, gaussian, solid

  /// The style to really use on a system that may lack some of them.
  public func available(glass: Bool, gaussian: Bool) -> BlurStyle {
    switch self {
    case .glass: return glass ? .glass : gaussian ? .gaussian : .solid
    case .gaussian: return gaussian ? .gaussian : glass ? .glass : .solid
    case .solid: return .solid
    }
  }
}

/// Strength of the Gaussian style.
public enum BlurStrength: String, Codable, CaseIterable, Sendable {
  case light, medium, strong

  /// Blur radius in points. It grows with the area, because taller areas hold larger text: a radius that hides
  /// small subtitles leaves large ones readable. Even `light` has to make text unreadable.
  public func radius(areaHeight: Double) -> Double {
    let share =
      switch self {
      case .light: 0.3
      case .medium: 0.45
      case .strong: 0.65
      }
    return max(16, min(areaHeight * share, 80))
  }

  /// Softened Gaussian radius used while adjusting position so subtitle placement is hinted at,
  /// yet large CJK subtitles (48–64 pt) remain unreadable.
  public func adjustRadius(areaHeight: Double) -> Double {
    let normal = radius(areaHeight: areaHeight)
    let halved = normal * 0.5
    let unreadableFloor = max(16, min(areaHeight * 0.26, 80))
    return min(normal, max(halved, unreadableFloor))
  }
}
