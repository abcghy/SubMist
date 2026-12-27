/// Accept only DNS names from HTTP(S) authorities. Browser URLs already use ASCII IDNA labels.
public struct WebsiteDomain: Hashable, Codable, Sendable {
  public let name: String

  public init?(_ input: String) {
    var text = input[...]
    if text.prefix(8).lowercased() == "https://" {
      text = text.dropFirst(8)
    } else if text.prefix(7).lowercased() == "http://" {
      text = text.dropFirst(7)
    }
    let authority = text.prefix { !"/?#".contains($0) }
    guard authority.allSatisfy({ $0.isASCII }) else { return nil }
    let parts = authority.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 1 || (parts.count == 2 && parts[1].allSatisfy(\.isNumber) && UInt16(parts[1]) != nil) else { return nil }
    var host = parts[0].lowercased()
    if host.hasSuffix(".") { host.removeLast() }
    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    guard host.count <= 253, labels.count >= 2, let suffix = labels.last,
      suffix.count >= 2, suffix.first?.isLetter == true, !["local", "localhost", "internal", "lan", "home"].contains(suffix),
      labels.allSatisfy({ label in
        (1...63).contains(label.count) && label.first != "-" && label.last != "-"
          && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
      })
    else { return nil }
    name = labels.count > 2 && labels.first == "www" && labels[1] != "www" ? String(host.dropFirst(4)) : host
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    let raw = try container.decode(String.self)
    guard let domain = Self(raw), domain.name == raw else {
      throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid website domain")
    }
    self = domain
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(name)
  }
}

public enum WebsiteRead: Sendable {
  case failed
  case page(WebsiteDomain?)

  public var domain: WebsiteDomain? {
    if case .page(let domain) = self { return domain }
    return nil
  }

  /// A front-tab query is only meaningful for the same window before and after the request.
  public func canRestore(requested: Int?, owner: Int, tracked: Int?, onScreen: [WindowSnapshot]) -> Bool {
    guard let requested, requested == PlayerTracker.frontBrowserPlayer(owner: owner, in: onScreen)?.id else { return false }
    if let tracked, tracked != requested, onScreen.contains(where: { $0.id == tracked }) { return false }
    if case .failed = self { return tracked == nil }
    return true
  }
}
