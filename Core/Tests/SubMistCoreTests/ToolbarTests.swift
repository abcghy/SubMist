import SubMistCore
import Testing

private let screen1080 = Rect(x: 0, y: 0, width: 1920, height: 1080)
private let defaultBar = Rect(x: 360, y: 868, width: 1200, height: 80)
private let toolbarSize = Size(width: 260, height: 44)

// MARK: - ToolbarHoverMachine

@Test func fastPassThroughNeverTriggersHintOrToolbar() {
  var machine = ToolbarHoverMachine()
  machine.pointerMoved(
    to: Point(x: 400, y: 900), at: 0.0, bar: defaultBar, toolbar: nil, popover: nil, isBlocked: false, isPeeking: false)
  #expect(machine.phase == .idle)
  // Moving > 24 pt resets the dwell timer before 0.18 s.
  machine.pointerMoved(
    to: Point(x: 450, y: 900), at: 0.10, bar: defaultBar, toolbar: nil, popover: nil, isBlocked: false, isPeeking: false)
  machine.advance(to: 0.20)
  #expect(machine.phase == .idle)
  // Leaving the bar clears timers completely.
  machine.pointerMoved(
    to: Point(x: 450, y: 1000), at: 0.22, bar: defaultBar, toolbar: nil, popover: nil, isBlocked: false, isPeeking: false)
  #expect(machine.pendingAnchorX == nil)
  #expect(machine.nextDeadline == nil)
  machine.advance(to: 1.0)
  #expect(machine.phase == .idle)
}

@Test func dwellShowsHintAt180msAndToolbarAt400ms() {
  var machine = ToolbarHoverMachine()
  machine.pointerMoved(
    to: Point(x: 800, y: 900), at: 1.0, bar: defaultBar, toolbar: nil, popover: nil, isBlocked: false, isPeeking: false)
  #expect(machine.pendingAnchorX == 800)
  #expect(machine.nextDeadline == 1.18)

  // Slight jitter <= 24 pt preserves the dwell anchor and timer.
  machine.pointerMoved(
    to: Point(x: 815, y: 905), at: 1.10, bar: defaultBar, toolbar: nil, popover: nil, isBlocked: false, isPeeking: false)
  #expect(machine.phase == .idle)

  machine.advance(to: 1.18)
  #expect(machine.phase == .hint)
  #expect(machine.pendingAnchorX == 815)
  #expect(machine.nextDeadline == 1.40)

  machine.advance(to: 1.40)
  #expect(machine.phase == .visible(anchorX: 815))
  #expect(machine.pendingAnchorX == nil)
  // Immediately schedules 3 s idle hide while pointer is on the bar.
  #expect(machine.nextDeadline == 4.40)
}

@Test func configuredDelayKeepsTheHintProportion() {
  #expect(ToolbarHoverMachine().showDelay == 0.40 && ToolbarHoverMachine().hintDelay == 0.18)
  var machine = ToolbarHoverMachine(showDelay: ToolbarHoverDelay.medium.seconds)
  #expect(machine.hintDelay == 0.113)
  machine.pointerMoved(
    to: Point(x: 800, y: 900), at: 1.0, bar: defaultBar, toolbar: nil, popover: nil, isBlocked: false, isPeeking: false)
  #expect(machine.nextDeadline == 1.113)
  machine.advance(to: 1.11)
  #expect(machine.phase == .idle)
  machine.advance(to: 1.113)
  #expect(machine.phase == .hint)
  machine.advance(to: 1.249)
  #expect(machine.phase == .hint)
  machine.advance(to: 1.25)
  #expect(machine.phase == .visible(anchorX: 800))
}

@Test func changedDelayAppliesFromTheNextDwell() {
  var machine = ToolbarHoverMachine()
  machine.pointerMoved(
    to: Point(x: 600, y: 900), at: 0.0, bar: defaultBar, toolbar: nil, popover: nil, isBlocked: false, isPeeking: false)
  machine.showDelay = ToolbarHoverDelay.short.seconds
  #expect(machine.nextDeadline == 0.18)
  machine.pointerMoved(
    to: Point(x: 700, y: 900), at: 0.1, bar: defaultBar, toolbar: nil, popover: nil, isBlocked: false, isPeeking: false)
  #expect(machine.nextDeadline == 0.1 + 0.068)
  machine.advance(to: 0.25)
  #expect(machine.phase == .visible(anchorX: 700))
}

@Test func shortDelayStillIgnoresAFastPassAndAnEarlyClick() {
  var machine = ToolbarHoverMachine(showDelay: ToolbarHoverDelay.short.seconds)
  // Crossing the bar towards the progress bar moves more than 24 pt every 0.1 s.
  for (i, y) in stride(from: 870.0, through: 945, by: 25).enumerated() {
    machine.pointerMoved(
      to: Point(x: 800, y: y), at: Double(i) * 0.1, bar: defaultBar, toolbar: nil, popover: nil, isBlocked: false, isPeeking: false)
    machine.advance(to: Double(i) * 0.1 + 0.099)
    #expect(!machine.phase.isVisible)
  }
  machine.pointerMoved(
    to: Point(x: 800, y: 1000), at: 0.4, bar: defaultBar, toolbar: nil, popover: nil, isBlocked: false, isPeeking: false)
  let inside = Point(x: 700, y: 900)
  machine.pointerMoved(to: inside, at: 1.0, bar: defaultBar, toolbar: nil, popover: nil, isBlocked: false, isPeeking: false)
  machine.pointerClicked(at: inside, at: 1.1, bar: defaultBar, toolbar: nil, popover: nil)
  machine.advance(to: 2.0)
  #expect(machine.phase == .idle)
}

@Test func hoverDelayChoicesAreFasterThanTheDesignByDefault() {
  #expect(ToolbarHoverDelay.allCases.map(\.seconds) == [0.15, 0.25, 0.40])
  #expect(ToolbarHoverDelay.default == .medium)
  #expect(ToolbarHoverDelay.long.seconds == ToolbarHoverMachine.defaultShowDelay)
  #expect(ToolbarHoverDelay.allCases.map(\.rawValue) == ["short", "medium", "long"])
}

@Test func alignmentChoosesBetweenPointerAndBarCenter() {
  #expect(ToolbarAlignment.default == .followPointer)
  #expect(ToolbarAlignment.followPointer.anchorX(pointerX: 500) == 500)
  #expect(ToolbarAlignment.center.anchorX(pointerX: 500) == nil)
  for side in [defaultBar, Rect(x: 360, y: 20, width: 1200, height: 80), Rect(x: 360, y: 20, width: 1200, height: 1000)] {
    let followed = ToolbarLayout.compute(
      bar: side, toolbarSize: toolbarSize, screen: screen1080, playerBounds: screen1080,
      anchorX: ToolbarAlignment.followPointer.anchorX(pointerX: 500))
    let centered = ToolbarLayout.compute(
      bar: side, toolbarSize: toolbarSize, screen: screen1080, playerBounds: screen1080,
      anchorX: ToolbarAlignment.center.anchorX(pointerX: 500))
    #expect(followed.frame.midX == 500 && followed.side == centered.side)
    #expect(centered.frame.midX == side.midX && centered.frame.y == followed.frame.y)
  }
  #expect(ToolbarPreferences() == ToolbarPreferences(alignment: .followPointer, hoverDelay: .medium, animationSpeed: .snappy))
  #expect(ToolbarAlignment(rawValue: "center") == .center && ToolbarAnimationSpeed(rawValue: "gentle") == .gentle)
}

@Test func largeMoveDuringHintResetsToIdle() {
  var machine = ToolbarHoverMachine()
  machine.pointerMoved(
    to: Point(x: 600, y: 900), at: 0.0, bar: defaultBar, toolbar: nil, popover: nil, isBlocked: false, isPeeking: false)
  machine.advance(to: 0.20)
  #expect(machine.phase == .hint)

  // Moving > 24 pt cancels the hint and restarts dwell from now.
  machine.pointerMoved(
    to: Point(x: 640, y: 900), at: 0.25, bar: defaultBar, toolbar: nil, popover: nil, isBlocked: false, isPeeking: false)
  #expect(machine.phase == .idle)
  #expect(machine.nextDeadline == 0.43)
}

@Test func clickBefore400msSuppressesDwellUntilLeavingBar() {
  var machine = ToolbarHoverMachine()
  let inside = Point(x: 700, y: 900)
  machine.pointerMoved(to: inside, at: 0.0, bar: defaultBar, toolbar: nil, popover: nil, isBlocked: false, isPeeking: false)
  machine.advance(to: 0.20)
  #expect(machine.phase == .hint)

  // Click passes through to the video and suppresses dwell for this visit.
  machine.pointerClicked(at: inside, at: 0.25, bar: defaultBar, toolbar: nil, popover: nil)
  #expect(machine.phase == .idle)
  #expect(machine.nextDeadline == nil)

  // Moving around inside the bar must NOT restart dwell.
  machine.pointerMoved(
    to: Point(x: 780, y: 900), at: 0.30, bar: defaultBar, toolbar: nil, popover: nil, isBlocked: false, isPeeking: false)
  #expect(machine.nextDeadline == nil)
  machine.advance(to: 2.0)
  #expect(machine.phase == .idle)

  // Leaving and re-entering re-enables dwell.
  machine.pointerMoved(
    to: Point(x: 780, y: 700), at: 2.1, bar: defaultBar, toolbar: nil, popover: nil, isBlocked: false, isPeeking: false)
  machine.pointerMoved(
    to: Point(x: 780, y: 900), at: 2.2, bar: defaultBar, toolbar: nil, popover: nil, isBlocked: false, isPeeking: false)
  machine.advance(to: 2.61)
  #expect(machine.phase == .visible(anchorX: 780))
}

@Test func leavingKeepZoneDismissesAfter500msAndReenteringCancels() {
  var machine = ToolbarHoverMachine()
  let toolbar = ToolbarLayout.compute(bar: defaultBar, toolbarSize: toolbarSize, screen: screen1080, anchorX: 960).frame
  machine.pointerMoved(
    to: Point(x: 960, y: 900), at: 0.0, bar: defaultBar, toolbar: nil, popover: nil, isBlocked: false, isPeeking: false)
  machine.advance(to: 0.40)
  #expect(machine.phase == .visible(anchorX: 960))

  // Inside 16 pt outset of the blur bar stays open.
  machine.pointerMoved(
    to: Point(x: 960, y: defaultBar.maxY + 15), at: 0.60, bar: defaultBar, toolbar: toolbar, popover: nil, isBlocked: false,
    isPeeking: false)
  #expect(machine.phase.isVisible)

  // Outside the 16 pt outset starts the 0.50 s dismiss timer.
  machine.pointerMoved(
    to: Point(x: 960, y: defaultBar.maxY + 30), at: 1.0, bar: defaultBar, toolbar: toolbar, popover: nil, isBlocked: false,
    isPeeking: false)
  #expect(machine.nextDeadline == 1.50)

  // Re-entering before 0.50 s cancels the dismiss timer.
  machine.pointerMoved(
    to: Point(x: 960, y: toolbar.midY), at: 1.30, bar: defaultBar, toolbar: toolbar, popover: nil, isBlocked: false, isPeeking: false)
  #expect(machine.nextDeadline == nil)
  machine.advance(to: 10.0)
  #expect(machine.phase.isVisible)  // Hovering toolbar never auto-hides.

  // Leaving again and waiting 0.50 s dismisses it.
  machine.pointerMoved(
    to: Point(x: 100, y: 100), at: 10.0, bar: defaultBar, toolbar: toolbar, popover: nil, isBlocked: false, isPeeking: false)
  machine.advance(to: 10.49)
  #expect(machine.phase.isVisible)
  machine.advance(to: 10.50)
  #expect(machine.phase == .idle)
}

@Test func hoveringStylePopoverPreventsAutoHide() {
  var machine = ToolbarHoverMachine()
  let placement = ToolbarLayout.compute(bar: defaultBar, toolbarSize: toolbarSize, screen: screen1080, anchorX: 960)
  let popover = ToolbarLayout.popoverFrame(
    size: Size(width: 256, height: 128), toolbar: placement, anchorButtonCenterX: placement.frame.midX, screen: screen1080
  ).frame

  machine.pointerMoved(
    to: Point(x: 960, y: 900), at: 0.0, bar: defaultBar, toolbar: nil, popover: nil, isBlocked: false, isPeeking: false)
  machine.advance(to: 0.40)
  machine.pointerMoved(
    to: Point(x: popover.midX, y: popover.midY), at: 0.8, bar: defaultBar, toolbar: placement.frame, popover: popover,
    isBlocked: false, isPeeking: false)
  #expect(machine.nextDeadline == nil)
  machine.advance(to: 20.0)
  #expect(machine.phase.isVisible)
}

@Test func idle3SecondsDismissesAndRequiresMoreThan24ptMoveToRestart() {
  var machine = ToolbarHoverMachine()
  machine.pointerMoved(
    to: Point(x: 900, y: 900), at: 0.0, bar: defaultBar, toolbar: nil, popover: nil, isBlocked: false, isPeeking: false)
  machine.advance(to: 0.40)
  #expect(machine.phase.isVisible)

  // Wait 3.0 s without moving -> auto-dismisses and parks at (900, 900).
  machine.advance(to: 3.39)
  #expect(machine.phase.isVisible)
  machine.advance(to: 3.40)
  #expect(machine.phase == .idle)
  #expect(machine.nextDeadline == nil)

  // Moving <= 24 pt does not restart dwell.
  machine.pointerMoved(
    to: Point(x: 920, y: 900), at: 4.0, bar: defaultBar, toolbar: nil, popover: nil, isBlocked: false, isPeeking: false)
  #expect(machine.nextDeadline == nil)
  machine.advance(to: 5.0)
  #expect(machine.phase == .idle)

  // Moving > 24 pt from parked anchor restarts dwell.
  machine.pointerMoved(
    to: Point(x: 930, y: 900), at: 5.0, bar: defaultBar, toolbar: nil, popover: nil, isBlocked: false, isPeeking: false)
  #expect(machine.nextDeadline == 5.18)
  machine.advance(to: 5.40)
  #expect(machine.phase == .visible(anchorX: 930))
}

@Test func blockedByOtherWindowPreventsShowingAndHidesImmediately() {
  var machine = ToolbarHoverMachine()
  machine.pointerMoved(
    to: Point(x: 900, y: 900), at: 0.0, bar: defaultBar, toolbar: nil, popover: nil, isBlocked: true, isPeeking: false)
  #expect(machine.phase == .idle)
  #expect(machine.nextDeadline == nil)

  // Show normally, then get covered by another window.
  machine.pointerMoved(
    to: Point(x: 900, y: 900), at: 1.0, bar: defaultBar, toolbar: nil, popover: nil, isBlocked: false, isPeeking: false)
  machine.advance(to: 1.40)
  #expect(machine.phase.isVisible)

  machine.setBlocked(true)
  #expect(machine.phase == .idle)
  #expect(machine.nextDeadline == nil)
}

@Test func peekingKeepsToolbarOpenEvenOutsideKeepZone() {
  var machine = ToolbarHoverMachine()
  let toolbar = ToolbarLayout.compute(bar: defaultBar, toolbarSize: toolbarSize, screen: screen1080, anchorX: 960).frame
  machine.pointerMoved(
    to: Point(x: 960, y: 900), at: 0.0, bar: defaultBar, toolbar: nil, popover: nil, isBlocked: false, isPeeking: false)
  machine.advance(to: 0.40)
  machine.pointerMoved(
    to: Point(x: 50, y: 50), at: 1.0, bar: defaultBar, toolbar: toolbar, popover: nil, isBlocked: false, isPeeking: true)
  #expect(machine.nextDeadline == nil)
  machine.advance(to: 5.0)
  #expect(machine.phase.isVisible)

  // Releasing peek outside keep zone resumes the 0.5 s hide timer.
  machine.setPeeking(
    false, pointer: Point(x: 50, y: 50), at: 5.0, bar: defaultBar, toolbar: toolbar, popover: nil, isBlocked: false)
  #expect(machine.nextDeadline == 5.50)
  machine.advance(to: 5.50)
  #expect(machine.phase == .idle)
}

// MARK: - ToolbarLayout

@Test func toolbarPlacesAboveByDefaultFollowingCursorAndClampedToBarEnds() {
  let center = ToolbarLayout.compute(bar: defaultBar, toolbarSize: toolbarSize, screen: screen1080, anchorX: 960)
  #expect(center.side == .above)
  #expect(center.frame == Rect(x: 830, y: 814, width: 260, height: 44))

  // Cursor near left end of bar: toolbar aligns with left end, does not exceed it.
  let left = ToolbarLayout.compute(bar: defaultBar, toolbarSize: toolbarSize, screen: screen1080, anchorX: 370)
  #expect(left.side == .above)
  #expect(left.frame.x == defaultBar.x)

  // Cursor near right end of bar: toolbar aligns with right end, does not exceed it.
  let right = ToolbarLayout.compute(bar: defaultBar, toolbarSize: toolbarSize, screen: screen1080, anchorX: 1550)
  #expect(right.side == .above)
  #expect(right.frame.maxX == defaultBar.maxX)
}

@Test func toolbarSwitchesToBelowWhenWithin66ptOfScreenTop() {
  // Exactly 66 pt from top fits above (66 - 10 - 44 = 12 pt margin).
  let exactTopBar = Rect(x: 360, y: 66, width: 1200, height: 80)
  let above = ToolbarLayout.compute(bar: exactTopBar, toolbarSize: toolbarSize, screen: screen1080, anchorX: 960)
  #expect(above.side == .above)
  #expect(above.frame.y == 12)

  // 65 pt from top (< 66) switches to below.
  let nearTopBar = Rect(x: 360, y: 65, width: 1200, height: 80)
  let below = ToolbarLayout.compute(bar: nearTopBar, toolbarSize: toolbarSize, screen: screen1080, anchorX: 960)
  #expect(below.side == .below)
  #expect(below.frame.y == 65 + 80 + 10)
}

@Test func toolbarPlacesInsideWhenBothAboveAndBelowAreBlocked() {
  // Bar is near top (y = 20) and tall enough that placing below would enter the bottom 96 pt player control zone.
  let hugeBar = Rect(x: 360, y: 20, width: 1200, height: 920)
  let inside = ToolbarLayout.compute(bar: hugeBar, toolbarSize: toolbarSize, screen: screen1080, anchorX: 960)
  #expect(inside.side == .inside)
  #expect(inside.frame.y == 28)  // 20 + 8

  // Also test windowed player where player bottom controls are higher than screen bottom.
  let player = Rect(x: 200, y: 20, width: 800, height: 220)
  let tallInWindow = Rect(x: 240, y: 24, width: 720, height: 80)
  // Below would be 24 + 80 + 10 + 44 = 158 > 240 - 96 (144) -> must go inside!
  let insideWindow = ToolbarLayout.compute(
    bar: tallInWindow, toolbarSize: toolbarSize, screen: screen1080, playerBounds: player, anchorX: 600)
  #expect(insideWindow.side == .inside)
  #expect(insideWindow.frame.y == 32)
}

@Test func narrowBarCentersToolbarAndAlwaysStays12ptFromScreenEdges() {
  let narrowCenter = Rect(x: 900, y: 800, width: 160, height: 60)
  let centered = ToolbarLayout.compute(bar: narrowCenter, toolbarSize: toolbarSize, screen: screen1080, anchorX: 910)
  #expect(centered.frame.midX == narrowCenter.midX)

  // Narrow bar flush with left edge of screen -> clamped to 12 pt from screen left.
  let leftEdgeBar = Rect(x: 0, y: 800, width: 160, height: 60)
  let leftClamped = ToolbarLayout.compute(bar: leftEdgeBar, toolbarSize: toolbarSize, screen: screen1080)
  #expect(leftClamped.frame.x == 12)

  // Narrow bar flush with right edge of a secondary display with offset origin.
  let secondScreen = Rect(x: -1440, y: 100, width: 1440, height: 900)
  let rightEdgeBar = Rect(x: -160, y: 700, width: 160, height: 60)
  let rightClamped = ToolbarLayout.compute(bar: rightEdgeBar, toolbarSize: toolbarSize, screen: secondScreen)
  #expect(rightClamped.frame.maxX == secondScreen.maxX - 12)
  #expect(rightClamped.side == .above)
}

@Test func stylePopoverPlacesOnCorrectSideAndStaysOnScreen() {
  let aboveBar = ToolbarLayout.compute(bar: defaultBar, toolbarSize: toolbarSize, screen: screen1080, anchorX: 960)
  let popAbove = ToolbarLayout.popoverFrame(
    size: Size(width: 256, height: 128), toolbar: aboveBar, anchorButtonCenterX: 960, screen: screen1080)
  #expect(!popAbove.opensBelow)
  #expect(popAbove.frame.maxY == aboveBar.frame.y - 10)

  // When toolbar is near top (side == .below), popover opens below toolbar.
  let topBar = Rect(x: 360, y: 28, width: 1200, height: 80)
  let belowBar = ToolbarLayout.compute(bar: topBar, toolbarSize: toolbarSize, screen: screen1080, anchorX: 960)
  let popBelow = ToolbarLayout.popoverFrame(
    size: Size(width: 256, height: 128), toolbar: belowBar, anchorButtonCenterX: 1900, screen: screen1080)
  #expect(popBelow.opensBelow)
  #expect(popBelow.frame.y == belowBar.frame.maxY + 10)
  #expect(popBelow.frame.maxX == screen1080.maxX - 12)
}

// MARK: - AreaEdit, DefaultPosition, Blocking & Adjust Radius

@Test func defaultPositionMatchesDesignSpec() {
  let resolved = RelativeArea.defaultArea(in: screen1080)
  #expect(abs(resolved.width - 1200) < 0.5)
  #expect(abs(resolved.height - 79.92) < 0.5)
  #expect(abs(resolved.midX - 960) < 0.5)
  #expect(abs((screen1080.maxY - resolved.maxY) - 1080 * 0.122) < 0.5)
}

@Test func handleHitTestingPrioritizesCornersOverSides() {
  let bar = Rect(x: 200, y: 400, width: 500, height: 80)
  // Corners have 28 × 28 (reach 14) target.
  #expect(bar.handleEdges(at: Point(x: 212, y: 412)) == [.left, .top])
  #expect(bar.handleEdges(at: Point(x: 713, y: 493)) == [.right, .bottom])
  // Sides have 20 pt thickness (reach 10).
  #expect(bar.handleEdges(at: Point(x: 450, y: 409)) == .top)
  #expect(bar.handleEdges(at: Point(x: 191, y: 440)) == .left)
  // Center interior moves whole bar.
  #expect(bar.handleEdges(at: Point(x: 450, y: 440)).isEmpty)
}

@Test func centerSnapAndRubberBandWorkDuringAdjustDrag() {
  let player = Rect(x: 100, y: 50, width: 1000, height: 600)  // midX = 600
  let bar = Rect(x: 320, y: 480, width: 500, height: 80)  // midX = 570

  // Moving +25 puts midX at 595 (within 8 pt of 600) -> snaps to midX = 600 (x = 350).
  let snapped = bar.draggedWithFeedback([], dx: 25, dy: 0, within: player)
  #expect(snapped.snappedCenterX)
  #expect(snapped.rect.x == 350)

  // Moving +45 puts midX at 615 (> 8 pt from 600) -> no snap.
  let unsnapped = bar.draggedWithFeedback([], dx: 45, dy: 0, within: player)
  #expect(!unsnapped.snappedCenterX)
  #expect(unsnapped.rect.x == 365)

  // Moving past left edge by 40 pt applies 0.25 rubber-band -> 10 pt past edge, then clamps back to edge.
  let over = bar.draggedWithFeedback([], dx: -260, dy: 0, within: player)
  #expect(over.rect.x == 90)
  #expect(over.rect.clamped(within: player).x == 100)

  // Keyboard nudge moves 1 pt or 10 pt without snapping to center.
  let nearCenter = Rect(x: 345, y: 480, width: 500, height: 80)  // midX = 595
  #expect(nearCenter.nudged(dx: 1, dy: -10, within: player) == Rect(x: 346, y: 470, width: 500, height: 80))
}

@Test func toolbarBlockedWhenAnotherNormalWindowCoversAreaOrToolbar() {
  let player = WindowSnapshot(id: 1, owner: 10, frame: Rect(x: 0, y: 0, width: 1200, height: 800))
  let overlay = WindowSnapshot(id: 2, owner: 99, frame: Rect(x: 200, y: 650, width: 800, height: 80), isNormalLevel: false)
  let area = Rect(x: 200, y: 650, width: 800, height: 80)
  let toolbar = Rect(x: 470, y: 596, width: 260, height: 44)

  // Unobstructed player -> not blocked.
  #expect(!OverlayStacking.isToolbarBlocked(windows: [overlay, player], player: 1, ownWindowIDs: [2], area: area, toolbar: toolbar))

  // Chat window overlapping blur area -> blocked.
  let chatOverArea = WindowSnapshot(id: 3, owner: 20, frame: Rect(x: 300, y: 600, width: 400, height: 200))
  #expect(
    OverlayStacking.isToolbarBlocked(
      windows: [chatOverArea, overlay, player], player: 1, ownWindowIDs: [2], area: area, toolbar: toolbar))

  // Chat window only overlapping the toolbar above -> blocked.
  let chatOverToolbar = WindowSnapshot(id: 4, owner: 20, frame: Rect(x: 400, y: 400, width: 300, height: 220))
  #expect(
    OverlayStacking.isToolbarBlocked(
      windows: [chatOverToolbar, overlay, player], player: 1, ownWindowIDs: [2], area: area, toolbar: toolbar))

  // Chat window far away in top-left -> not blocked.
  let chatAway = WindowSnapshot(id: 5, owner: 20, frame: Rect(x: 0, y: 0, width: 200, height: 200))
  #expect(
    !OverlayStacking.isToolbarBlocked(
      windows: [chatAway, overlay, player], player: 1, ownWindowIDs: [2], area: area, toolbar: toolbar))
}

@Test func adjustRadiusSoftensStrongAndNeverDropsBelowSafeFloor() {
  #expect(BlurStrength.strong.adjustRadius(areaHeight: 100) < BlurStrength.strong.radius(areaHeight: 100))
  #expect(BlurStrength.medium.adjustRadius(areaHeight: 100) < BlurStrength.medium.radius(areaHeight: 100))
  #expect(BlurStrength.light.adjustRadius(areaHeight: 80) >= 20)
  #expect(BlurStrength.light.adjustRadius(areaHeight: 10) >= 16)
}

@Test func springValueBouncesAndSnapsWithReducedMotion() {
  var spring = SpringValue(value: 4)
  spring.setTarget(24, duration: 0.45, bounce: 0.20, reducedMotion: false)
  var peak = 4.0
  for _ in 0..<90 {
    spring.step(dt: 1.0 / 60)
    peak = max(peak, spring.value)
  }
  #expect(peak > 24.0)  // Underdamped spring overshoots slightly.
  #expect(spring.isSettled)
  #expect(spring.value == 24)

  spring.setTarget(4, duration: 0.45, bounce: 0.20, reducedMotion: true)
  #expect(spring.isSettled)
  #expect(spring.value == 4)
}
