import Foundation
import SubMistCore
import Testing

private let window = Rect(x: 100, y: 100, width: 800, height: 400)
private let bar = Rect(x: 200, y: 400, width: 400, height: 50)
private let area = RelativeArea(bar, in: window)

@Test(arguments: ResizeBehavior.allCases)
func resizeGeometry(_ behavior: ResizeBehavior) {
  func resolve(_ frame: Rect) -> Rect { behavior.resolve(area, reference: window.size, in: frame) }
  let moved = Rect(x: -800, y: 0, width: 800, height: 400)
  #expect(resolve(moved) == Rect(x: -700, y: 300, width: 400, height: 50))
  let full = Rect(x: 0, y: 0, width: 1600, height: 800)
  #expect(
    resolve(full) == (behavior == .keepSize ? Rect(x: 400, y: 700, width: 400, height: 50) : Rect(x: 200, y: 600, width: 800, height: 100)))
  let tiny = Rect(x: 20, y: 12, width: 120, height: 30)
  let small = resolve(tiny)
  #expect(small == small.clamped(within: tiny))
  if behavior == .keepSize {
    #expect(small == tiny)
    #expect(resolve(Rect(x: 0, y: 0, width: 420, height: 1200)) == Rect(x: 0, y: 1100, width: 400, height: 50))
  }
  #expect(resolve(window) == bar)
}

@Test func resizeSettlesOnce() {
  var detection = ResizeDetection()
  var last = window.size
  func sample(_ width: Double, _ time: Double) -> Bool {
    let size = Size(width: width, height: last.height)
    defer { last = size }
    return detection.shouldDetect(from: last, to: size, now: time)
  }
  #expect(!sample(800, 0))
  #expect(!sample(801, 1))
  #expect(!sample(801, 2))
  for i in 1...20 { #expect(!sample(801 + Double(i), 2 + Double(i) / 10)) }
  #expect(!sample(821, 4.59))
  #expect(sample(821, 4.61))
  #expect(!sample(821, 5))
  #expect(!sample(1600, 6))
  #expect(!sample(821, 6.1))
  #expect(!sample(821, 7))
}

@Test func resizeProfiles() throws {
  var store = AppProfileStore()
  var app = SavedAppProfile(bundleIdentifier: "player", area: area, style: .glass, strength: .medium)
  store.save(app)
  func reload() throws -> AppProfileStore {
    try JSONDecoder().decode(AppProfileStore.self, from: JSONEncoder().encode(store))
  }
  let legacy = try #require(try reload()[app.id])
  #expect(legacy.resizeBehavior == nil && legacy.referenceSize == nil)
  var site = SavedAppProfile(
    bundleIdentifier: "player", area: area, style: .solid, strength: .medium, domain: WebsiteDomain("video.example.com"))
  site.resizeBehavior = .redetect
  store.save(site)
  app.resizeBehavior = .keepSize
  app.referenceSize = window.size
  store.save(app)
  #expect(try reload() == store)
  for invalid in [Size(width: 0, height: 50), Size(width: .infinity, height: 50), Size(width: 50, height: .infinity)] {
    app.referenceSize = invalid
    store.save(app)
    #expect(store[app.id]?.referenceSize == window.size)
  }
}
