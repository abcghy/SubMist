import SubMistCore
import Testing

private let screen = Rect(x: 0, y: 0, width: 1920, height: 1080)
private func window(_ id: Int, owner: Int = 7, _ frame: Rect = Rect(x: 100, y: 100, width: 960, height: 540), normal: Bool = true)
  -> WindowSnapshot
{
  WindowSnapshot(id: id, owner: owner, frame: frame, isNormalLevel: normal)
}
private func locate(_ tracker: inout PlayerTracker, _ onScreen: [WindowSnapshot], existing: Set<Int>) -> Int? {
  tracker.locate(onScreen: onScreen, screens: [screen], existing: { existing })?.id
}

@Test func followsThePlayerAmongOtherWindowsOfTheSameApp() {
  var t = PlayerTracker(player: window(1), existing: [1, 2])
  #expect(locate(&t, [window(2), window(1)], existing: [1, 2]) == 1)
}
@Test func hidesWhenThePlayerIsMinimisedOrOnAnotherSpace() {
  var t = PlayerTracker(player: window(1), existing: [1, 2])
  #expect(locate(&t, [window(2)], existing: [1, 2]) == nil)
}
@Test func ignoresAnOldFullScreenWindowOfTheSameApp() {
  var t = PlayerTracker(player: window(1), existing: [1, 2])
  #expect(locate(&t, [window(2, screen)], existing: [1, 2]) == nil)
}
@Test func followsTheStandInWhileEnteringFullScreenThenReturns() {
  var t = PlayerTracker(player: window(1), existing: [1])
  #expect(locate(&t, [window(9, screen)], existing: [1, 9]) == 9)
  #expect(locate(&t, [window(1, screen)], existing: [1]) == 1)
}
@Test func doesNotJumpToANewSmallWindowWhileThePlayerIsMinimised() {
  var t = PlayerTracker(player: window(1), existing: [1])
  #expect(locate(&t, [window(9)], existing: [1, 9]) == nil)
}
@Test func movesToANewWindowOnceThePlayerIsClosed() {
  var t = PlayerTracker(player: window(1), existing: [1])
  #expect(locate(&t, [window(9)], existing: [9]) == 9)
  #expect(t.player == 9)
}
@Test func neverFollowsAnotherApp() {
  var t = PlayerTracker(player: window(1), existing: [1])
  #expect(locate(&t, [window(9, owner: 8, screen)], existing: [9]) == nil)
}
@Test func picksTheFrontmostWindowUnderTheDrawnArea() {
  let area = Rect(x: 300, y: 500, width: 400, height: 60)
  let menu = window(5, normal: false)
  let tiny = window(6, Rect(x: 450, y: 480, width: 120, height: 100))
  let elsewhere = window(3, Rect(x: 1200, y: 0, width: 700, height: 400))
  #expect(PlayerTracker.window(under: area, in: [menu, tiny, elsewhere, window(1), window(2)])?.id == 1)
  #expect(PlayerTracker.window(under: Rect(x: 0, y: 1000, width: 100, height: 40), in: [window(1)]) == nil)
}
// Safari shows the old and the full screen window together for a moment.
@Test func followsAFullScreenWindowNoticedWhileThePlayerWasStillVisible() {
  var t = PlayerTracker(player: window(1), existing: [1])
  t.remember(existing: [1])
  t.remember(existing: [1, 9])
  #expect(locate(&t, [window(9, screen)], existing: [1, 9]) == 9)
}
// Safari keeps the old window on the other Space, so the player counts as visible there.
@Test func followsTheFullScreenWindowAgainAfterALongVisitToAnotherSpace() {
  var t = PlayerTracker(player: window(1), existing: [1])
  #expect(locate(&t, [window(9, screen)], existing: [1, 9]) == 9)
  for _ in 0..<5 {
    #expect(locate(&t, [window(1)], existing: [1, 9]) == 1)
    t.remember(existing: [1, 9])
  }
  #expect(locate(&t, [window(9, screen)], existing: [1, 9]) == 9)
}
@Test func ignoresAWindowThatHasBeenOpenForAWhile() {
  var t = PlayerTracker(player: window(1), existing: [1])
  t.remember(existing: [1, 2])
  t.remember(existing: [1, 2])
  #expect(locate(&t, [window(2, screen)], existing: [1, 2]) == nil)
}

private func safariInFullScreen() -> PlayerTracker {
  PlayerTracker(player: window(9, screen), existing: [1, 2, 9], screens: [screen], safariOffScreen: [window(1), window(2)])
}

@Test func returnsToSafariOriginalAndReusesItsFullScreenWindow() {
  var t = safariInFullScreen()
  let full = window(9, screen)
  let all: Set<Int> = [1, 2, 9]
  #expect(locate(&t, [full], existing: all) == 9)
  t.remember(existing: all)
  let sliding = window(1, Rect(x: -400, y: 100, width: 960, height: 540))
  #expect(locate(&t, [full, sliding, window(2)], existing: all) == 9)
  #expect(locate(&t, [window(1), window(2)], existing: all) == 1)
  #expect(t.player == 1)
  t.remember(existing: all)
  t.remember(existing: all)
  #expect(locate(&t, [full], existing: all) == 9)
  #expect(locate(&t, [window(2)], existing: all) == nil)
  #expect(locate(&t, [window(1)], existing: all) == 1)
}

@Test func switchingSpacesDoesNotBindSafariToAnOldWindow() {
  var t = safariInFullScreen()
  let all: Set<Int> = [1, 2, 9]
  #expect(locate(&t, [window(9, screen)], existing: all) == 9)
  #expect(locate(&t, [window(1)], existing: all) == nil)
  #expect(locate(&t, [window(9, screen), window(2), window(1)], existing: all) == 9)
  #expect(locate(&t, [window(2), window(1)], existing: all) == nil)
  #expect(t.player == 9)
}

@Test func losingSafariOriginalDuringExitDoesNotSelectAnotherWindow() {
  var t = safariInFullScreen()
  #expect(locate(&t, [window(9, screen), window(1)], existing: [1, 2, 9]) == 9)
  #expect(locate(&t, [window(2), window(3)], existing: [2, 3]) == nil)
  #expect(t.player == 9)
}

@Test func drawingInWindowedSafariStillFollowsANewFullScreenWindow() {
  var t = PlayerTracker(player: window(1), existing: [1, 2], screens: [screen], safariOffScreen: [window(2)])
  #expect(locate(&t, [window(9, screen)], existing: [1, 2, 9]) == 9)
}

@Test func nativeSafariFullScreenDoesNotBlockWebFullScreen() {
  for leaveNativeFirst in [false, true] {
    var t = safariInFullScreen()
    let all: Set<Int> = [1, 2, 9]
    #expect(locate(&t, [window(9, screen)], existing: all) == 9)
    if leaveNativeFirst {
      #expect(locate(&t, [window(9), window(1)], existing: all) == 9)
    }
    #expect(locate(&t, [window(10, screen)], existing: all.union([10])) == 10)
    #expect(t.player == 9)
  }
}

@Test func closingNativeSafariFullScreenDoesNotAdoptDesktopWindow() {
  var t = safariInFullScreen()
  let sliding = window(1, Rect(x: -492, y: 100, width: 960, height: 540))
  #expect(locate(&t, [window(9, screen), sliding], existing: [1, 2, 9]) == 9)
  #expect(locate(&t, [window(1)], existing: [1, 2]) == nil)
  #expect(t.player == 9)
}

@Test func nativeSafariToolbarOrWindowedFrameRulesOutDesktopCandidate() {
  let toolbar = window(8, Rect(x: 0, y: 0, width: 1920, height: 90))
  for visible in [[toolbar, window(9, screen)], [window(9)]] {
    var t = safariInFullScreen()
    let all: Set<Int> = [1, 2, 8, 9]
    #expect(locate(&t, visible, existing: all) == 9)
    #expect(locate(&t, [window(9, screen), window(1)], existing: all) == 9)
    #expect(locate(&t, [window(1)], existing: all) == nil)
    #expect(t.player == 9)
  }
}

@Test func safariRestoresOnItsOwnDisplayUsingTheLiveFrame() {
  let second = Rect(x: 1920, y: 0, width: 1920, height: 1080)
  let other = window(2, Rect(x: 2000, y: 100, width: 960, height: 540))
  let sliding = window(1, Rect(x: -400, y: 100, width: 960, height: 540))
  let live = window(1, Rect(x: 98, y: 100, width: 960, height: 540))
  let all: Set<Int> = [1, 2, 9]
  var t = PlayerTracker(player: window(9, screen), existing: all, screens: [screen, second], safariOffScreen: [window(1)])
  func sample(_ windows: [WindowSnapshot]) -> WindowSnapshot? {
    t.locate(onScreen: windows, screens: [screen, second], existing: { all })
  }
  #expect(sample([window(9, screen), other, sliding])?.id == 9)
  #expect(sample([other]) == nil)
  #expect(sample([other, live]) == live)
  #expect(t.player == 1)
}

@Test func safariOffScreenOrderDoesNotDetermineWhichWindowSlidesBack() {
  let all: Set<Int> = [1, 2, 9]
  var t = PlayerTracker(player: window(9, screen), existing: all, screens: [screen], safariOffScreen: [window(2), window(1)])
  let sliding = window(1, Rect(x: -400, y: 100, width: 960, height: 540))
  #expect(locate(&t, [window(9, screen), sliding, window(2)], existing: all) == 9)
  #expect(locate(&t, [window(9, screen), window(1), window(2)], existing: all) == 9)
  #expect(locate(&t, [window(1), window(2)], existing: all) == 1)
}

@Test func safariReturnExpiresAfterTheTransition() {
  let all: Set<Int> = [1, 9]
  var t = PlayerTracker(player: window(9, screen), existing: all, screens: [screen], safariOffScreen: [window(1)])
  #expect(locate(&t, [window(9, screen), window(1)], existing: all) == 9)
  #expect(locate(&t, [], existing: all) == nil)
  #expect(locate(&t, [], existing: all) == nil)
  #expect(locate(&t, [window(1)], existing: all) == nil)
}

@Test func restoringUsesFirstPlayableWindowOfSelectedApp() {
  let windows = [window(1, owner: 8), window(2, normal: false), window(3, .zero), window(4), window(5)]
  #expect(PlayerTracker.frontPlayer(owner: 7, in: windows)?.id == 4)
  #expect(PlayerTracker.frontPlayer(owner: 9, in: windows) == nil)
}

@Test func browserTabCannotBelongToAPlayerBehindASmallWindow() {
  let small = window(2, Rect(x: 0, y: 0, width: 260, height: 300))
  #expect(PlayerTracker.frontBrowserPlayer(owner: 7, in: [small, window(1)]) == nil)
  #expect(PlayerTracker.frontBrowserPlayer(owner: 7, in: [window(3, owner: 8), window(1), small])?.id == 1)
}

@Test func browserSkipsOnlyAnAlignedToolbarImmediatelyAboveThePlayer() {
  let player = window(1, Rect(x: 0, y: 32, width: 1920, height: 1048))
  let toolbar = window(2, Rect(x: 0, y: 0, width: 1920, height: 48))
  let popup = window(3, Rect(x: 10, y: 0, width: 1920, height: 48))
  #expect(PlayerTracker.frontBrowserPlayer(owner: 7, in: [toolbar, player])?.id == 1)
  #expect(PlayerTracker.frontBrowserPlayer(owner: 7, in: [popup, player]) == nil)
  #expect(PlayerTracker.frontBrowserPlayer(owner: 7, in: [toolbar, popup, player]) == nil)
}

@Test func websiteCanMoveOnlyAfterTrackedWindowLeavesScreen() {
  let page = WebsiteRead.page(WebsiteDomain("example.com"))
  #expect(page.canRestore(requested: 2, owner: 7, tracked: 1, onScreen: [window(2)]))
  #expect(!WebsiteRead.failed.canRestore(requested: 2, owner: 7, tracked: 1, onScreen: [window(2)]))
}

@Test func websiteReadBelongsToTrackedWindow() {
  let page = WebsiteRead.page(WebsiteDomain("example.com"))
  #expect(page.canRestore(requested: 1, owner: 7, tracked: 1, onScreen: [window(1)]))
  #expect(!page.canRestore(requested: 1, owner: 7, tracked: 2, onScreen: [window(2), window(1)]))
  #expect(!page.canRestore(requested: 2, owner: 7, tracked: 1, onScreen: [window(2), window(1)]))
  #expect(!page.canRestore(requested: nil, owner: 7, tracked: nil, onScreen: []))
  #expect(page.canRestore(requested: 1, owner: 7, tracked: nil, onScreen: [window(1)]))
}

@Test func failedReadPreservesLiveBlurButNonWebPageRestoresFallback() {
  #expect(!WebsiteRead.failed.canRestore(requested: 1, owner: 7, tracked: 1, onScreen: [window(1)]))
  #expect(WebsiteRead.failed.canRestore(requested: 1, owner: 7, tracked: nil, onScreen: [window(1)]))
  #expect(WebsiteRead.page(nil).canRestore(requested: 1, owner: 7, tracked: 1, onScreen: [window(1)]))
}
