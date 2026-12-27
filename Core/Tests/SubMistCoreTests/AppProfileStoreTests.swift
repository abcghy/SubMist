import Foundation
import SubMistCore
import Testing

private let player = SavedAppProfile(bundleIdentifier: "test.player", area: .defaultPosition, style: .gaussian, strength: .strong)

@Test func profileRoundTrip() throws {
  var store = AppProfileStore()
  store.save(player)
  let data = try JSONEncoder().encode(store)
  let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
  #expect(json["schemaVersion"] as? Int == 1)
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
