import SubMistCore
import Testing

private typealias Flow = ScreenCapturePermissionFlow

/// A flow whose guide shows the page that belongs to `access`.
private func showing(_ access: ScreenCaptureAccess) -> Flow {
  var flow = Flow()
  _ = flow.handle(.detectionWanted(access))
  return flow
}

@Test func accessFollowsFromWhatSubMistHasAskedBefore() {
  func access(_ canCapture: Bool, _ asked: Bool, _ askedThisRun: Bool) -> ScreenCaptureAccess {
    ScreenCaptureAccess(canCapture: canCapture, hasRequested: asked, hasRequestedThisRun: askedThisRun)
  }
  #expect(access(false, false, false) == .notRequested)
  #expect(access(false, true, false) == .denied)
  #expect(access(false, true, true) == .needsRestart)
  // Being able to capture beats everything SubMist remembers.
  for asked in [false, true] {
    for askedThisRun in [false, true] {
      #expect(access(true, asked, askedThisRun) == .granted)
    }
  }
}

@Test func grantedAccessDetectsWithoutAnyGuide() {
  var flow = Flow()
  let effects = flow.handle(.detectionWanted(.granted))
  #expect(effects == [.detectSubtitles])
  #expect(flow.page == nil)
}

@Test func firstUseExplainsBeforeAsking() {
  var flow = Flow()
  let effects = flow.handle(.detectionWanted(.notRequested))
  #expect(effects == [.showGuide])
  #expect(flow.page == .explanation)

  let onContinue = flow.handle(.continueChosen)
  #expect(onContinue == [.requestAccess])
  #expect(flow.page == .explanation)
}

@Test func asksOnlyAfterContinueOrOpenSettings() {
  // Nothing but a choice in the guide may lead to the system prompt.
  let others: [Flow.Event] = [
    .detectionWanted(.granted), .detectionWanted(.notRequested), .detectionWanted(.denied), .detectionWanted(.needsRestart),
    .requestReturned(granted: true), .requestReturned(granted: false), .drawManuallyChosen, .dismissed,
  ]
  for start in [Flow(), showing(.notRequested), showing(.denied), showing(.needsRestart)] {
    for event in others {
      var flow = start
      let effects = flow.handle(event)
      #expect(!effects.contains(.requestAccess))
      #expect(!effects.contains(.openSettings))
    }
  }
}

@Test func refusedRequestKeepsTheGuideAndStartsNothingByItself() {
  var flow = showing(.notRequested)
  let effects = flow.handle(.requestReturned(granted: false))
  // The system prompt may still be on screen, so no drawing overlay may cover it.
  #expect(effects == [])
  #expect(flow.page == .needsRestart)

  let fallback = flow.handle(.drawManuallyChosen)
  #expect(fallback == [.closeGuide, .drawManually])
  #expect(flow.page == nil)
}

@Test func grantedRequestDetects() {
  var flow = showing(.notRequested)
  let effects = flow.handle(.requestReturned(granted: true))
  #expect(effects == [.closeGuide, .detectSubtitles])
  #expect(flow.page == nil)
}

@Test func deniedAndNeedsRestartOfferSettingsAndManualDrawing() {
  for access in [ScreenCaptureAccess.denied, .needsRestart] {
    var flow = showing(access)
    #expect(flow.page == (access == .denied ? .denied : .needsRestart))
    let onContinue = flow.handle(.continueChosen)
    #expect(onContinue == [])

    let settings = flow.handle(.openSettingsChosen)
    #expect(settings == [.requestAccess, .openSettings])
    let answer = flow.handle(.requestReturned(granted: false))
    #expect(answer == [])
    // Having been sent to the settings, the next thing to do is to reopen SubMist.
    #expect(flow.page == .needsRestart)

    let fallback = flow.handle(.drawManuallyChosen)
    #expect(fallback == [.closeGuide, .drawManually])
  }
}

@Test func explanationHasNoSettingsButton() {
  var flow = showing(.notRequested)
  let effects = flow.handle(.openSettingsChosen)
  #expect(effects == [])
  #expect(flow.page == .explanation)
}

@Test func drawingByHandNeedsNoPermission() {
  var flow = showing(.notRequested)
  let effects = flow.handle(.drawManuallyChosen)
  #expect(effects == [.closeGuide, .drawManually])
  #expect(flow.page == nil)
}

@Test func notNowClosesWithoutDoingAnything() {
  for access in [ScreenCaptureAccess.notRequested, .denied, .needsRestart] {
    var flow = showing(access)
    let effects = flow.handle(.dismissed)
    #expect(effects == [.closeGuide])
    #expect(flow.page == nil)
    // The window's close notification may arrive after the flow has ended.
    let again = flow.handle(.dismissed)
    #expect(again == [])
  }
}

@Test func nothingHappensWithoutAGuide() {
  let events: [Flow.Event] = [
    .continueChosen, .requestReturned(granted: true), .requestReturned(granted: false), .openSettingsChosen, .drawManuallyChosen,
    .dismissed,
  ]
  for event in events {
    var flow = Flow()
    let effects = flow.handle(event)
    #expect(effects == [])
    #expect(flow.page == nil)
  }
}

@Test func accessGrantedWhileTheGuideIsOpenClosesItAndDetects() {
  for access in [ScreenCaptureAccess.notRequested, .denied, .needsRestart] {
    var flow = showing(access)
    let effects = flow.handle(.detectionWanted(.granted))
    #expect(effects == [.closeGuide, .detectSubtitles])
    #expect(flow.page == nil)
  }
}

@Test func askingAgainAfterNotNowExplainsAgain() {
  var flow = showing(.notRequested)
  _ = flow.handle(.dismissed)
  let effects = flow.handle(.detectionWanted(.notRequested))
  #expect(effects == [.showGuide])
  #expect(flow.page == .explanation)
}
