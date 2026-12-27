import SubMistCore
import Testing

private let bounds = Rect(x: 0, y: 0, width: 1000, height: 600)
private let area = Rect(x: 200, y: 400, width: 500, height: 100)

@Test func drawingWorksInAnyDirectionAndIgnoresClicks() {
  #expect(Rect(draggedFrom: 300, 200, to: 100, 100) == Rect(x: 100, y: 100, width: 200, height: 100))
  #expect(Rect(draggedFrom: 100, 100, to: 103, 101) == nil)
}
@Test func findsEdgesAndCorners() {
  #expect(area.edges(nearX: 450, y: 450, reach: 8).isEmpty)
  #expect(area.edges(nearX: 203, y: 450, reach: 8) == .left)
  #expect(area.edges(nearX: 698, y: 497, reach: 8) == [.right, .bottom])
}
@Test func movingStaysInsideTheWindow() {
  #expect(area.dragged([], dx: 50, dy: -20, within: bounds) == Rect(x: 250, y: 380, width: 500, height: 100))
  #expect(area.dragged([], dx: 900, dy: 900, within: bounds) == Rect(x: 500, y: 500, width: 500, height: 100))
}
@Test func resizingKeepsTheOppositeEdgeAndAMinimumSize() {
  #expect(area.dragged([.left, .top], dx: 100, dy: 30, within: bounds) == Rect(x: 300, y: 430, width: 400, height: 70))
  #expect(area.dragged(.right, dx: -900, dy: 0, within: bounds) == Rect(x: 200, y: 400, width: Rect.minimumAreaWidth, height: 100))
  #expect(area.dragged(.bottom, dx: 0, dy: 900, within: bounds) == Rect(x: 200, y: 400, width: 500, height: 200))
}
@Test func relativeAreaFollowsTheWindow() {
  let relative = RelativeArea(area, in: bounds)
  #expect(relative.resolved(in: Rect(x: 50, y: 60, width: 1000, height: 600)) == Rect(x: 250, y: 460, width: 500, height: 100))
  #expect(relative.resolved(in: Rect(x: 0, y: 0, width: 2000, height: 1200)) == Rect(x: 400, y: 800, width: 1000, height: 200))
}
@Test func stylesFallBackWhenMissing() {
  #expect(BlurStyle.glass.available(glass: false, gaussian: true) == .gaussian)
  #expect(BlurStyle.gaussian.available(glass: true, gaussian: false) == .glass)
  #expect(BlurStyle.gaussian.available(glass: false, gaussian: false) == .solid)
}
@Test func strongerAndTallerMeansMoreBlur() {
  #expect(BlurStrength.light.radius(areaHeight: 100) < BlurStrength.strong.radius(areaHeight: 100))
  #expect(BlurStrength.light.radius(areaHeight: 60) < BlurStrength.light.radius(areaHeight: 160))
  #expect(BlurStrength.light.radius(areaHeight: 10) == 16)
}
@Test func roundingNeverShrinksTheArea() {
  #expect(Rect(x: 10.5, y: 20.2, width: 100, height: 30.5).roundedOut == Rect(x: 10, y: 20, width: 101, height: 31))
  #expect(area.roundedOut == area)
}
