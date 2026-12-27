import Foundation
import SubMistCore
import Testing

private let player = SavedAppProfile(bundleIdentifier: "test.player", area: .defaultPosition, style: .gaussian, strength: .strong)

@Test func profileRoundTrip() throws {
  var store = AppProfileStore()
  store.save(player)
  let data = try JSONEncoder().encode(store)
  let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
  #expect(json["schemaVersion"] as? Int == 2)
  let apps = try #require(json["apps"] as? [[String: Any]])
  #expect(Set(apps[0].keys) == ["bundleIdentifier", "area", "style", "strength", "isEnabled"])
  #expect(try JSONDecoder().decode(AppProfileStore.self, from: data) == store)
}

@Test func profilesAreIndependent() throws {
  var store = AppProfileStore()
  #expect(store[player.id] == nil)
  store.save(player)
  let other = SavedAppProfile(bundleIdentifier: "test.other", area: .defaultPosition, style: .solid, strength: .light)
  store.save(other)
  var changed = player
  changed.area.y = 0.4
  changed.isEnabled = false
  changed.strength = .medium
  changed.style = .glass
  store.save(changed)
  store = try JSONDecoder().decode(AppProfileStore.self, from: JSONEncoder().encode(store))
  #expect(store.apps.count == 2)
  #expect(store[player.id] == changed)
  #expect(store[other.id] == other)
  store.remove(player.id)
  store.remove(player.id)
  #expect(store.apps == [other])
}

@Test(arguments: [
  "", "{", "{}", #"{"apps":[]}"#, #"{"schemaVersion":0,"apps":[]}"#, #"{"schemaVersion":2,"apps":[]}"#, #"{"schemaVersion":1,"apps":[{}]}"#,
])
func rejectsUnreadableStore(_ json: String) {
  #expect(throws: DecodingError.self) { try JSONDecoder().decode(AppProfileStore.self, from: Data(json.utf8)) }
}

@Test func rejectsInvalidProfiles() throws {
  let entry = String(decoding: try JSONEncoder().encode(player), as: UTF8.self)
  for invalid in [
    entry + "," + entry, entry.replacingOccurrences(of: player.id, with: ""), entry.replacingOccurrences(of: "gaussian", with: "unknown"),
    entry.replacingOccurrences(of: "0.625", with: "100"),
  ] {
    let json = #"{"schemaVersion":1,"apps":[\#(invalid)]}"#
    #expect(throws: DecodingError.self) { try JSONDecoder().decode(AppProfileStore.self, from: Data(json.utf8)) }
  }
}

@Test func domains() {
  for input in [
    "YouTube.COM", "HTTPS://WWW.YouTube.com.:443/watch?v=secret#frag", "youtube.com?next=https://example.org", "youtube.com?x",
    "http://youtube.com#x",
  ] {
    #expect(WebsiteDomain(input)?.name == "youtube.com")
  }
  #expect(WebsiteDomain("music.YouTube.com:80/")?.name == "music.youtube.com")
  #expect(WebsiteDomain("a.b.co.uk")?.name == "a.b.co.uk")
  for input in [
    "", " ", "about:blank", "file:///clip", "data:text/html", "chrome://settings.com", "localhost", "host.local", "127.0.0.1", "[::1]",
    "https://", "a..com", "x-.com", "-x.com", "a.com:65536", "a.com:", "user@x.com", "bad host.com", "x.com\\evil",
    String(repeating: "a", count: 64) + ".org",
  ] {
    #expect(WebsiteDomain(input) == nil)
  }
}

@Test func websiteMigrationAndMatching() throws {
  let entry = String(decoding: try JSONEncoder().encode(player), as: UTF8.self)
  let old = #"{"schemaVersion":1,"apps":[\#(entry)]}"#
  var store = try JSONDecoder().decode(AppProfileStore.self, from: Data(old.utf8))
  #expect(store.apps == [player] && store.websites.isEmpty)
  let domain = try #require(WebsiteDomain("https://www.example.com/private?key=secret"))
  let site = SavedAppProfile(
    bundleIdentifier: player.id, area: player.area, style: .solid, strength: .light, isEnabled: false, domain: domain)
  store.save(site)
  store.save(site)
  #expect(store.match(player.id, domain: domain) == site)
  #expect(store.match("other", domain: domain) == nil)
  #expect(store.match(player.id, domain: nil) == player)
  #expect(store.match(player.id, domain: WebsiteDomain("other.com")) == player)
  let data = try JSONEncoder().encode(store)
  let json = String(decoding: data, as: UTF8.self)
  #expect(!json.contains("private") && !json.contains("secret") && !json.contains("https"))
  #expect(try JSONDecoder().decode(AppProfileStore.self, from: data) == store)
  let invalid = json.replacingOccurrences(of: domain.name, with: "example.com?secret")
  #expect(throws: DecodingError.self) { try JSONDecoder().decode(AppProfileStore.self, from: Data(invalid.utf8)) }
  store.remove(site.id)
  #expect(store.match(player.id, domain: domain) == player)
}

@Test func rejectsMalformedWebsiteStores() throws {
  let site = SavedAppProfile(
    bundleIdentifier: player.id, area: player.area, style: .solid, strength: .light, domain: WebsiteDomain("video.example.com"))
  let entry = String(decoding: try JSONEncoder().encode(site), as: UTF8.self)
  let app = String(decoding: try JSONEncoder().encode(player), as: UTF8.self)
  for json in [
    #"{"schemaVersion":3,"apps":[],"websites":[]}"#,
    #"{"schemaVersion":2,"apps":[\#(entry)],"websites":[]}"#,
    #"{"schemaVersion":2,"apps":[],"websites":[\#(app)]}"#,
    #"{"schemaVersion":2,"apps":[],"websites":[\#(entry),\#(entry)]}"#,
  ] {
    #expect(throws: DecodingError.self) { try JSONDecoder().decode(AppProfileStore.self, from: Data(json.utf8)) }
  }
}

@Test func websiteReadBelongsToTrackedWindow() {
  let page = WebsiteRead.page(WebsiteDomain("example.com"))
  #expect(page.canRestore(requested: 1, front: 1, tracked: 1))
  #expect(!page.canRestore(requested: 1, front: 2, tracked: 2))
  #expect(!page.canRestore(requested: 2, front: 2, tracked: 1))
  #expect(!page.canRestore(requested: nil, front: nil, tracked: nil))
  #expect(page.canRestore(requested: 1, front: 1, tracked: nil))
}

@Test func failedReadPreservesLiveBlurButNonWebPageRestoresFallback() {
  #expect(!WebsiteRead.failed.canRestore(requested: 1, front: 1, tracked: 1))
  #expect(WebsiteRead.failed.canRestore(requested: 1, front: 1, tracked: nil))
  #expect(WebsiteRead.page(nil).canRestore(requested: 1, front: 1, tracked: 1))
}
