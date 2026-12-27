public struct SavedAppProfile: Codable, Equatable, Sendable, Identifiable {
  public let bundleIdentifier: String
  public var id: String { bundleIdentifier }
  public var area: RelativeArea
  public var style: BlurStyle
  public var strength: BlurStrength
  public var isEnabled: Bool

  public init(bundleIdentifier: String, area: RelativeArea, style: BlurStyle, strength: BlurStrength, isEnabled: Bool = true) {
    self.bundleIdentifier = bundleIdentifier
    self.area = area
    self.style = style
    self.strength = strength
    self.isEnabled = isEnabled
  }

  fileprivate var isValid: Bool {
    !bundleIdentifier.isEmpty && area.x >= 0 && area.y >= 0 && area.width > 0 && area.height > 0
      && area.x + area.width <= 1.0000001 && area.y + area.height <= 1.0000001
  }
}

/// Website rules can add a separate collection alongside apps in a later schema.
public struct AppProfileStore: Codable, Equatable, Sendable {
  public static let currentVersion = 1
  public let schemaVersion: Int
  public private(set) var apps: [SavedAppProfile]

  public init() {
    schemaVersion = Self.currentVersion
    apps = []
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    schemaVersion = try values.decode(Int.self, forKey: .schemaVersion)
    guard schemaVersion == Self.currentVersion else {
      throw DecodingError.dataCorruptedError(forKey: .schemaVersion, in: values, debugDescription: "Unsupported profile version")
    }
    apps = try values.decode([SavedAppProfile].self, forKey: .apps)
    guard apps.allSatisfy(\.isValid), Set(apps.map(\.id)).count == apps.count else {
      throw DecodingError.dataCorruptedError(forKey: .apps, in: values, debugDescription: "Invalid or duplicate app profile")
    }
  }

  public subscript(bundleIdentifier: String) -> SavedAppProfile? {
    apps.first { $0.id == bundleIdentifier }
  }

  public mutating func save(_ profile: SavedAppProfile) {
    guard profile.isValid else { return }
    if let index = apps.firstIndex(where: { $0.id == profile.id }) {
      apps[index] = profile
    } else {
      apps.append(profile)
    }
  }

  public mutating func remove(_ bundleIdentifier: String) {
    apps.removeAll { $0.id == bundleIdentifier }
  }
}
