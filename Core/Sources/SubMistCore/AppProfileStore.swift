public struct SavedAppProfile: Codable, Equatable, Sendable, Identifiable {
  public let bundleIdentifier: String
  public let domain: WebsiteDomain?
  public var id: String { bundleIdentifier + (domain.map { "/" + $0.name } ?? "") }
  public var area: RelativeArea
  public var resizeBehavior: ResizeBehavior?
  public var referenceSize: Size?
  public var style: BlurStyle
  public var strength: BlurStrength
  public var isEnabled: Bool

  public init(
    bundleIdentifier: String, area: RelativeArea, style: BlurStyle, strength: BlurStrength, isEnabled: Bool = true,
    domain: WebsiteDomain? = nil
  ) {
    self.domain = domain
    self.bundleIdentifier = bundleIdentifier
    self.area = area
    self.style = style
    self.strength = strength
    self.isEnabled = isEnabled
  }

  fileprivate var isValid: Bool {
    if let referenceSize,
      !(referenceSize.width.isFinite && referenceSize.height.isFinite && referenceSize.width > 0 && referenceSize.height > 0)
    {
      return false
    }
    return !bundleIdentifier.isEmpty && !bundleIdentifier.contains("/") && area.x >= 0 && area.y >= 0 && area.width > 0 && area.height > 0
      && area.x + area.width <= 1.0000001 && area.y + area.height <= 1.0000001
  }
}

public struct AppProfileStore: Codable, Equatable, Sendable {
  public static let currentVersion = 2
  public let schemaVersion: Int
  public private(set) var apps: [SavedAppProfile]
  public private(set) var websites: [SavedAppProfile]

  public init() {
    schemaVersion = Self.currentVersion
    apps = []
    websites = []
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    schemaVersion = Self.currentVersion
    let version = try values.decode(Int.self, forKey: .schemaVersion)
    guard version == 1 || version == Self.currentVersion else {
      throw DecodingError.dataCorruptedError(forKey: .schemaVersion, in: values, debugDescription: "Unsupported profile version")
    }
    apps = try values.decode([SavedAppProfile].self, forKey: .apps)
    websites = version == 1 ? [] : try values.decode([SavedAppProfile].self, forKey: .websites)
    guard websites.allSatisfy({ $0.isValid && $0.domain != nil }), Set(websites.map(\.id)).count == websites.count else {
      throw DecodingError.dataCorruptedError(forKey: .websites, in: values, debugDescription: "Invalid or duplicate website profile")
    }
    guard apps.allSatisfy({ $0.isValid && $0.domain == nil }), Set(apps.map(\.id)).count == apps.count else {
      throw DecodingError.dataCorruptedError(forKey: .apps, in: values, debugDescription: "Invalid or duplicate app profile")
    }
  }

  public subscript(id: String) -> SavedAppProfile? {
    (id.contains("/") ? websites : apps).first { $0.id == id }
  }

  public func match(_ bundleIdentifier: String, domain: WebsiteDomain?) -> SavedAppProfile? {
    if let domain, let site = websites.first(where: { $0.bundleIdentifier == bundleIdentifier && $0.domain == domain }) {
      return site
    }
    return self[bundleIdentifier]
  }

  public mutating func save(_ profile: SavedAppProfile) {
    guard profile.isValid else { return }
    let key = profile.domain == nil ? \Self.apps : \Self.websites
    if let index = self[keyPath: key].firstIndex(where: { $0.id == profile.id }) {
      self[keyPath: key][index] = profile
    } else {
      self[keyPath: key].append(profile)
    }
  }

  public mutating func remove(_ id: String) {
    apps.removeAll { $0.id == id }
    websites.removeAll { $0.id == id }
  }
}
