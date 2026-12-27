import SubMistCore
import Testing

private let player = WindowSnapshot(id: 1, frame: Rect(x: 0, y: 0, width: 1000, height: 600))
private let blur = WindowSnapshot(id: 2, frame: Rect(x: 100, y: 450, width: 800, height: 100))

private func decide(_ windows: [WindowSnapshot]) -> OverlayStacking {
  .decide(windows: windows, player: player.id, overlay: blur.id, area: blur.frame)
}
private func window(_ id: Int, x: Double, y: Double, normal: Bool = true) -> WindowSnapshot {
  WindowSnapshot(id: id, frame: Rect(x: x, y: y, width: 300, height: 300), isNormalLevel: normal)
}

@Test func floatsWhenNothingCoversTheSubtitles() {
  #expect(decide([blur, player]) == .floating)
}
@Test func floatsRightAfterAClickPutThePlayerInFront() {
  #expect(decide([player, blur]) == .floating)
}
@Test func givesWayToAChatWindowOverTheSubtitles() {
  #expect(decide([window(3, x: 700, y: 300), blur, player]) == .directlyAbovePlayer)
}
@Test func keepsFloatingWhenTheChatWindowIsElsewhere() {
  #expect(decide([window(3, x: 700, y: 0), blur, player]) == .floating)
}
@Test func ignoresWindowsBehindThePlayer() {
  #expect(decide([blur, player, window(3, x: 700, y: 300)]) == .floating)
}
@Test func ignoresMenusAndTheDock() {
  #expect(decide([window(3, x: 700, y: 300, normal: false), blur, player]) == .floating)
}
@Test func hidesWhenThePlayerIsGone() {
  #expect(decide([blur, window(3, x: 0, y: 0)]) == .hidden)
}
@Test func touchingEdgesDoNotOverlap() {
  let a = Rect(x: 0, y: 0, width: 10, height: 10)
  #expect(!a.overlaps(Rect(x: 10, y: 0, width: 5, height: 5)))
  #expect(a.overlaps(Rect(x: 9, y: 9, width: 5, height: 5)))
}
