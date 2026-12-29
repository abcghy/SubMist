// Runs the real app classes against stand-in windows of another process. Needs a desktop, takes about half a minute.
// Mouse events are handed straight to our own panels, so no permission is needed. See run.sh.
import AppKit
import Carbon.HIToolbox
import SubMistCore
import os

setbuf(stdout, nil)
@MainActor var failures = 0
/// Set once there is a blur: prints what the app and the system say at the moment of a failure.
@MainActor var report: () -> Void = {}
@MainActor func check(_ ok: Bool, _ what: String, _ detail: String = "") {
  if !ok {
    failures += 1
    report()
  }
  print(ok ? "ok    " : "FAIL  ", what, detail.isEmpty ? "" : "(\(detail))")
}
@MainActor func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
@MainActor func wait(_ limit: Double, until done: () -> Bool) -> Double? {
  let t = Date()
  while Date().timeIntervalSince(t) < limit {
    if done() { return Date().timeIntervalSince(t) }
    spin(0.005)
  }
  return nil
}
@MainActor final class Stand {
  let process = Process(), input = Pipe()
  init(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ title: String, bundled: Bool = false) {
    process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent(
      bundled ? "ProfilePlayer.app/Contents/MacOS/player" : "player")
    process.arguments = ["\(x)", "\(y)", "\(w)", "\(h)", title]
    process.standardInput = input
    try! process.run()
    _ = wait(5) { self.window != nil }
  }
  func send(_ s: String) { input.fileHandleForWriting.write((s + "\n").data(using: .utf8)!) }
  var window: WindowSnapshot? {
    WindowList.onScreen().filter { $0.owner == Int(process.processIdentifier) && $0.isNormalLevel && $0.frame.height > 150 }.max {
      $0.frame.width < $1.frame.width
    }
  }
}
@MainActor func mouse(_ type: NSEvent.EventType, _ window: NSWindow, _ screenPoint: NSPoint) {
  let e = NSEvent.mouseEvent(
    with: type, location: window.convertPoint(fromScreen: screenPoint), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
  window.sendEvent(e)
}
@MainActor func drag(_ window: NSWindow, _ from: NSPoint, _ to: NSPoint) {
  mouse(.leftMouseDown, window, from)
  mouse(.leftMouseDragged, window, NSPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2))
  mouse(.leftMouseDragged, window, to)
  mouse(.leftMouseUp, window, to)
}
/// Stands in for macOS, so that the checks never make it prompt for screen recording, and every call to it is counted.
@MainActor final class FakeCapture {
  var allowed = false
  var looked = 0
  var asked = 0
  var opened = 0
  var system: ScreenCapturePermission.System {
    ScreenCapturePermission.System(
      canCapture: {
        self.looked += 1
        return self.allowed
      },
      requestAccess: {
        self.asked += 1
        return self.allowed
      },
      openSettings: { self.opened += 1 })
  }
}
/// Presses a button of a SwiftUI window the way VoiceOver does. False when there is no such button to read out.
@MainActor func press(_ label: String, in window: NSWindow?) -> Bool {
  func find(_ element: AnyObject) -> AnyObject? {
    if element.accessibilityRole?() == .button && element.accessibilityLabel?() == label { return element }
    return (element.accessibilityChildren?() ?? []).lazy.compactMap { find($0 as AnyObject) }.first
  }
  guard let content = window?.contentView, let button = find(content) else { return false }
  _ = button.accessibilityPerformPress?()
  spin(0.3)
  return true
}
@MainActor func containsStaticText(_ expected: String, in window: NSWindow?) -> Bool {
  func find(_ element: AnyObject) -> Bool {
    if element.accessibilityRole?() == .staticText {
      let value: String? = element.accessibilityValue?()
      if value == expected || element.accessibilityLabel?() == expected { return true }
    }
    return (element.accessibilityChildren?() ?? []).contains { find($0 as AnyObject) }
  }
  guard let content = window?.contentView else { return false }
  return find(content)
}
/// True when any element reads out `expected` as its label, title or value.
@MainActor func containsLabel(_ expected: String, in window: NSWindow?) -> Bool {
  guard let content = window?.contentView else { return false }
  return containsLabel(expected, under: content)
}

@MainActor func containsLabel(_ expected: String, under element: AnyObject) -> Bool {
  let value: Any? = element.accessibilityValue?()
  if element.accessibilityLabel?() == expected || element.accessibilityTitle?() == expected || value as? String == expected {
    return true
  }
  return (element.accessibilityChildren?() ?? []).contains { containsLabel(expected, under: $0 as AnyObject) }
}

@MainActor func settingsSidebar(in window: NSWindow?, preferences: AppPreferences, selected: SettingsTab) -> Bool {
  let expected: [(SettingsTab, String)] = [
    (.general, preferences.localized("General")), (.style, preferences.localized("Style")),
    (.shortcuts, preferences.localized("Shortcuts")), (.apps, preferences.localized("Apps")),
  ]
  guard let selectedIndex = expected.firstIndex(where: { $0.0 == selected }) else { return false }
  func matches(_ view: NSView) -> Bool {
    // A grouped Form can also contain a table. Match the ordered rows of one list, never labels across the window.
    if let table = view as? NSTableView, !table.isHiddenOrHasHiddenAncestor, !table.visibleRect.isEmpty,
      table.numberOfRows == expected.count,
      table.selectedRowIndexes == IndexSet(integer: selectedIndex)
    {
      return expected.enumerated().allSatisfy { index, item in
        guard let row = table.rowView(atRow: index, makeIfNecessary: false) else { return false }
        return containsLabel(item.1, under: row)
      }
    }
    return view.subviews.contains(where: matches)
  }
  guard let content = window?.contentView else { return false }
  return matches(content)
}

@MainActor func checkSettingsSidebarRecovery(_ windows: AppWindows, preferences: AppPreferences) {
  func findSplit(_ view: NSView) -> NSSplitView? {
    if let split = view as? NSSplitView, split.isVertical, split.arrangedSubviews.count == 2 { return split }
    for child in view.subviews {
      if let split = findSplit(child) { return split }
    }
    return nil
  }
  guard let window = windows.settingsWindow, let content = window.contentView, let split = findSplit(content) else {
    check(false, "settings window has a sidebar divider")
    return
  }
  split.setPosition(0, ofDividerAt: 0)
  spin(0.3)
  window.close()
  windows.openSettings()
  check(
    wait(3) {
      windows.settingsWindow === window && window.isVisible
        && settingsSidebar(in: window, preferences: preferences, selected: .apps)
        && containsLabel(preferences.localized("Remember blur by website"), in: window)
    } != nil,
    "reopening the same settings page after moving the divider keeps the sidebar visible")
}

@MainActor func checkCorruptProfileSettings(
  defaults: UserDefaults, preferences: AppPreferences, screenCapture: ScreenCapturePermission
) {
  let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  let corruptURL = directory.appending(path: "profiles.json")
  try? Data("{not valid json".utf8).write(to: corruptURL)

  let manager = BlurManager(screenCapture: screenCapture, defaults: defaults, profileFile: ProfileFile(url: corruptURL))
  defer { manager.unregisterHotKeys() }
  check(manager.profileFileError, "corrupt profiles.json sets profileFileError")

  let windows = AppWindows(manager: manager, preferences: preferences)
  windows.openSettings(tab: .apps)
  defer { windows.settingsWindow?.close() }
  check(
    wait(3) { settingsSidebar(in: windows.settingsWindow, preferences: preferences, selected: .apps) } != nil,
    "settings sidebar keeps 4 unique sections when profiles.json is unreadable")
  let errorText = preferences.localized("App settings could not be saved. Changes are temporary.")
  let appsContent = preferences.localized("Remember blur by website")
  check(
    wait(3) {
      containsStaticText(errorText, in: windows.settingsWindow)
        && containsStaticText(appsContent, in: windows.settingsWindow)
    } != nil,
    "corrupt profile error and apps controls appear together in the Apps tab")
}
@MainActor func near(_ a: Rect, _ b: Rect) -> Bool {
  abs(a.x - b.x) < 1.5 && abs(a.y - b.y) < 1.5 && abs(a.width - b.width) < 1.5 && abs(a.height - b.height) < 1.5
}

@MainActor func checkProfiles(defaults: UserDefaults, screenCapture: ScreenCapturePermission) {
  let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let file = ProfileFile(url: directory.appending(path: "profiles.json"))
  let id = "org.submist.checks.player"
  let stand = Stand(100, 120, 700, 420, "profile", bundled: true)
  defer { stand.process.terminate() }
  spin(0.5)
  guard let frame = stand.window?.frame else {
    check(false, "profile player opened")
    return
  }
  let area: RelativeArea
  do {
    let original = BlurManager(screenCapture: screenCapture, defaults: defaults, profileFile: file)
    defer { original.unregisterHotKeys() }
    original.add(Rect(x: frame.x + 80, y: frame.y + 280, width: 520, height: 65))
    guard let live = original.blurs.first, live.bundleIdentifier == id else {
      check(false, "profile player has a stable bundle identifier")
      return
    }
    live.style = .gaussian
    live.strength = .strong
    live.resetToDefaultPosition()
    check((try? file.load()[id]?.area) == live.area, "reset saves the default position")
    live.nudge(dx: 12, dy: -14)
    area = live.area
    original.editProfile(id) { $0.resizeBehavior = .keepSize }
    original.isEnabled = false
  }

  let other = Stand(350, 200, 400, 300, "chat")
  defer { other.process.terminate() }
  func activate(_ target: Stand) -> Bool {
    target.send("front")
    return wait(2) { NSWorkspace.shared.frontmostApplication?.processIdentifier == target.process.processIdentifier } != nil
  }
  check(activate(other), "switch to unrelated app")
  let restored = BlurManager(screenCapture: screenCapture, defaults: defaults, profileFile: file)
  defer { restored.unregisterHotKeys() }
  check(restored.blurs.isEmpty && restored.profiles[id]?.area == area, "history loads without covering other apps")
  check(activate(stand) && wait(2) { restored.blurs.first?.panel.isVisible == true } != nil, "switch restores blur after manager restart")
  guard let live = restored.blurs.first else { return }
  check(live.area == area && live.style == .gaussian && live.strength == .strong, "restores adjusted area and independent appearance")
  check(live.resizeBehavior == .keepSize && live.referenceSize == frame.size, "restores fixed size and reference dimensions")
  restored.editProfile(id) { $0.resizeBehavior = nil }
  check(live.resizeBehavior == .proportional, "clearing an override restores the default immediately")
  func checkReturn(_ blur: AppBlur, _ label: String) {
    var gaps: [Int] = []
    for i in 0..<8 {
      guard activate(other) else { break }
      spin(0.52 + Double(i % 4) * 0.055)
      stand.send("front")
      var start: TimeInterval?
      let finished = wait(1) {
        let windows = WindowList.onScreen()
        guard let player = windows.firstIndex(where: { $0.owner == Int(stand.process.processIdentifier) && $0.frame.height > 150 }),
          let chat = windows.firstIndex(where: { $0.owner == Int(other.process.processIdentifier) && $0.frame.height > 150 }),
          player < chat
        else { return false }
        start = start ?? ProcessInfo.processInfo.systemUptime
        return windows.firstIndex(where: { $0.id == blur.panel.windowNumber }).map { $0 < player } == true
      }
      guard finished != nil, let start else { break }
      gaps.append(Int((ProcessInfo.processInfo.systemUptime - start) * 1000))
    }
    let limit = ProcessInfo.processInfo.environment["CI"] == nil ? 80 : 300
    check(gaps.count == 8 && gaps.max()! < limit, "bundled player returns promptly, " + label, "ms: \(gaps)")
  }
  checkReturn(live, "default")
  restored.setShown(false, for: live)
  check(activate(other) && activate(stand), "switch away and back while hidden")
  spin(0.3)
  check(!live.panel.isVisible && restored.blurs.count == 1 && (try? file.load()[id]?.isEnabled) == false, "hidden profile stays hidden")
  restored.editProfile(id) { $0.isEnabled = true }
  check(live.panel.isVisible, "enabling a saved profile shows its blur")
  restored.deleteProfile(id)
  check(restored.blurs.isEmpty && !live.panel.isVisible && (try? file.load().apps.isEmpty) == true, "deletion removes live and saved blur")
  let access = BrowserAccess()
  check(
    [
      "com.apple.Safari", "com.google.Chrome", "company.thebrowser.Browser", "com.brave.Browser", "com.microsoft.edgemac",
      "com.vivaldi.Vivaldi", "org.chromium.Chromium",
    ].allSatisfy(access.supports) && !access.supports("org.mozilla.firefox") && !access.supports(id),
    "only supported browsers use Automation")
  for (browser, expected) in [("company.thebrowser.Browser", "WiND"), ("com.google.Chrome", "cwin")] {
    let url = BrowserAccess.urlQuery(browser)
    let tab = url.forKeyword(AEKeyword(keyAEContainer))
    let window = tab?.forKeyword(AEKeyword(keyAEContainer))
    func code(_ value: String) -> OSType { value.utf8.reduce(0) { $0 << 8 | UInt32($1) } }
    check(
      window?.forKeyword(AEKeyword(keyAEDesiredClass))?.typeCodeValue == code(expected)
        && tab?.forKeyword(AEKeyword(keyAEKeyData))?.typeCodeValue == code("acTa")
        && url.forKeyword(AEKeyword(keyAEKeyData))?.typeCodeValue == code("URL "), "URL query matches " + browser)
  }
  let state = OSAllocatedUnfairLock(
    initialState: (allowed: false, prompts: 0, started: 0, reads: 0, slow: false, fail: false, site: WebsiteDomain("example.com")))
  let mock = BrowserAccess(
    supports: { $0 == id },
    permission: { _, prompt in
      state.withLock {
        if prompt { $0.prompts += 1 }
        return $0.allowed
      }
    },
    read: { _, _ in
      if state.withLock({ state in
        state.started += 1
        return state.slow
      }) {
        Thread.sleep(forTimeInterval: 0.2)
      }
      return state.withLock {
        $0.reads += 1
        return $0.fail ? .failed : .page($0.site)
      }
    })
  restored.unregisterHotKeys()
  let manager = BlurManager(screenCapture: screenCapture, defaults: defaults, profileFile: file, browser: mock)
  defer {
    manager.unregisterHotKeys()
    manager.rememberWebsites = false
  }
  let pid = stand.process.processIdentifier
  let box = Rect(x: frame.x + 90, y: frame.y + 180, width: 420, height: 60)
  manager.add(box)
  let fallback = manager.profiles[id]
  manager.rememberWebsites = true
  check(wait(2) { manager.permissions[pid] == false } != nil, "denied browser access is detected without prompting")
  manager.add(box)
  check(
    manager.profiles[id] == fallback && manager.blurs.first?.panel.isVisible == true && state.withLock { $0.reads == 0 && $0.prompts == 0 },
    "manual blur works without access or URL reads")
  state.withLock { $0.allowed = true }
  manager.updateBrowserPermissions()
  check(wait(2) { manager.permissions[pid] == true } != nil, "permission can be restored")
  manager.add(Rect(x: frame.x + 80, y: frame.y + 280, width: 520, height: 65))
  guard let site = manager.profiles.websites.first else {
    check(false, "website saved")
    return
  }
  manager.editProfile(site.id) {
    $0.style = .solid
    $0.resizeBehavior = .keepSize
  }
  check(
    manager.blurs.first?.resizeBehavior == .keepSize && (try? file.load()[site.id]?.resizeBehavior) == .keepSize,
    "website resize override applies and persists")
  manager.editProfile(site.id) { $0.resizeBehavior = nil }
  check(
    manager.blurs.first?.style == .solid && site.area != fallback?.area && (try? file.load()[id]) == fallback,
    "website edit leaves app profile intact")
  state.withLock { $0.site = WebsiteDomain("second.example.com") }
  check(wait(3) { manager.blurs.first?.area == fallback?.area } != nil, "unmatched tab restores app area")
  manager.add(box)
  state.withLock { $0.site = site.domain }
  check(
    wait(3) { manager.blurs.first?.area == site.area && manager.blurs.first?.style == .solid } != nil,
    "switching back restores website area and style")
  guard let video = manager.blurs.first else { return }
  state.withLock { $0.slow = true }
  checkReturn(video, "200 ms browser reply")
  state.withLock { $0.slow = false }
  func poll() -> Bool {
    let before = state.withLock { $0.reads }
    guard wait(3, until: { state.withLock { $0.reads > before } }) != nil else { return false }
    spin(0.1)
    return true
  }
  state.withLock { $0.fail = true }
  check(poll() && manager.blurs.first === video && video.panel.isVisible, "failed read keeps site instead of falling back")
  state.withLock {
    $0.fail = false
    $0.site = nil
  }
  stand.send("sibling")
  check(
    wait(2) { PlayerTracker.frontPlayer(owner: Int(pid), in: WindowList.onScreen())?.id != video.lastPlayerID } != nil
      && poll() && manager.blurs.first === video && video.panel.isVisible, "another browser window cannot move blur to app fallback")
  manager.deleteProfile(id)
  check(poll() && manager.blurs.first === video && video.panel.isVisible, "another window cannot remove a site-only blur")
  state.withLock { $0.fail = true }
  stand.send("front")
  check(
    wait(2) { PlayerTracker.frontPlayer(owner: Int(pid), in: WindowList.onScreen())?.id == video.lastPlayerID } != nil
      && poll() && manager.blurs.first === video && video.panel.isVisible, "timeout keeps a site-only blur")
  stand.send("sibling")
  check(
    wait(2) { PlayerTracker.frontPlayer(owner: Int(pid), in: WindowList.onScreen())?.id != video.lastPlayerID } != nil,
    "sibling window returns to front")
  state.withLock {
    $0.fail = false
    $0.site = site.domain
  }
  manager.add(box)
  let manual = manager.blurs.first
  check(
    poll() && manual?.domain == nil && manual?.panel.isVisible == true && manager.blurs.first === manual,
    "front site cannot replace a manual selection in a background window")
  stand.send("front")
  check(wait(3) { manager.blurs.first?.domain == site.domain } != nil, "returning to tracked window resumes site matching")
  stand.send("toolbar")
  stand.send("fullscreen")
  spin(3)
  if let full = stand.window?.frame, full.width > frame.width {
    let redraw = Rect(x: full.x + 120, y: full.y + 240, width: 480, height: 55)
    manager.add(redraw)
    let expected = RelativeArea(redraw, in: full)
    check(
      manager.blurs.first?.domain == site.domain && manager.profiles[id] == fallback,
      "full-screen toolbar allows saving the site without overwriting app settings")
    stand.send("fullscreen")
    spin(3)
    check(
      poll() && manager.blurs.first?.area == expected && manager.blurs.first?.panel.isVisible == true,
      "site redraw survives leaving native full screen")
  } else {
    check(false, "profile player entered full screen")
    stand.send("fullscreen")
    spin(3)
  }

  guard let original = manager.blurs.first else {
    check(false, "video blur present before minimising")
    return
  }
  let originalID = original.lastPlayerID
  stand.send("minimise")
  stand.send("sibling")
  check(
    wait(3) {
      guard let sibling = stand.window else { return false }
      return sibling.id != originalID && !original.panel.isVisible
    } != nil,
    "minimising video hides its blur")
  state.withLock { $0.site = WebsiteDomain("second.example.com") }
  check(poll() && manager.blurs.first === original, "sibling site keeps the minimised video's blur attached")
  state.withLock { $0.site = site.domain }
  // A slow tracking tick is itself 250 ms, plus scheduling and window-list work.
  // Observe the actual next query boundary, including reads that have started but not yet returned.
  let beforeRestore = state.withLock { $0.started }
  stand.send("restore")
  stand.send("front")
  check(wait(3) { stand.window?.id == originalID } != nil, "original window restored")
  // Use the same run loop and mode as the tracking timer. If the main thread stalls across
  // the deadline, let the already scheduled tick run first, but never grant a second interval.
  let deadline = Timer(timeInterval: 0.25, repeats: false) { _ in
    MainActor.assumeIsolated {
      check(original.panel.isVisible, "restored blur is visible within one idle tracking interval")
    }
  }
  RunLoop.main.add(deadline, forMode: .common)
  let start = ProcessInfo.processInfo.systemUptime
  while !original.panel.isVisible && deadline.isValid { spin(0.005) }
  deadline.invalidate()
  let delay = ProcessInfo.processInfo.systemUptime - start
  let visibleInTime = manager.blurs.first === original && original.lastPlayerID == originalID && original.panel.isVisible
  // AppKit can report isVisible before WindowServer publishes the new order.
  // Check that separately, without extending the visibility deadline or allowing another browser read.
  let orderDelay = wait(0.25) {
    let windows = WindowList.onScreen()
    guard let overlay = windows.firstIndex(where: { $0.id == original.panel.windowNumber }),
      let player = windows.firstIndex(where: { $0.id == originalID })
    else { return false }
    return overlay < player
  }
  let interveningReads = state.withLock { $0.started - beforeRestore }
  check(
    visibleInTime && orderDelay != nil && interveningReads == 0
      && manager.blurs.first === original && original.lastPlayerID == originalID && original.panel.isVisible,
    "restored video is covered before the next browser poll",
    "visible: \(visibleInTime) after \(Int(delay * 1000)) ms, order: \(orderDelay.map { Int($0 * 1000) } ?? -1) ms, reads: \(interveningReads)"
  )
  state.withLock { $0.allowed = false }
  check(
    wait(3) { manager.permissions[pid] == false && manager.blurs.first?.area == fallback?.area } != nil,
    "revocation returns to app settings")
  let reads = state.withLock { $0.reads }
  spin(2.2)
  check(state.withLock { $0.reads == reads && $0.prompts == 0 }, "denial stops polling without prompting")
  manager.deleteProfile(site.id)
  check((try? file.load().websites.count) == 1 && manager.profiles[id] == fallback, "website removal preserves other settings")

}

@MainActor func checkToolbarMotion() {
  let toolbar = ToolbarPanel(
    style: .gaussian, strength: .medium,
    callbacks: .init(
      onPeekChange: { _ in }, onAdjust: {}, onClose: {}, onRedraw: {}, onResetDefault: {}, onDone: {},
      onStyleChange: { _ in }, onStrengthChange: { _ in }, onPopoverVisibilityChange: { _ in }))
  let screen = Rect(appKit: NSScreen.screens[0].visibleFrame)
  toolbar.accessibilityForCheck = (false, false)
  defer { toolbar.hide(immediate: true) }
  func show(_ side: ToolbarSide, mode: ToolbarPanel.Mode = .hover) {
    let bar = Rect(x: screen.midX - 360, y: side == .above ? screen.midY : screen.y + 32, width: 720, height: 80)
    toolbar.show(
      mode: mode, bar: bar, screen: screen, playerBounds: side == .inside ? bar : screen,
      anchorX: screen.midX + (side == .above ? -130 : 130))
  }
  if #available(macOS 26, *) {
    toolbar.prepareHover(
      bar: Rect(x: screen.midX - 360, y: screen.midY, width: 720, height: 80),
      screen: screen, playerBounds: screen, anchorX: screen.midX)
    spin(0.1)
    check(
      !toolbar.isVisible
        && toolbar.panels.allSatisfy { window in
          let center = NSPoint(x: window.frame.midX, y: window.frame.midY)
          return window.isVisible && window.alphaValue > 0 && window.alphaValue <= 0.005
            && !toolbar.ownWindowIDs.contains(NSWindow.windowNumber(at: center, belowWindowWithWindowNumber: 0))
        },
      "glass warms without intercepting clicks")
    toolbar.hide()
    check(toolbar.panels.allSatisfy { !$0.isVisible }, "cancelled dwell orders out every warm window")
  }
  /// Where a capsule is drawn on screen: its fixed window plus the content's offset inside it.
  func drawn(_ i: Int) -> Rect {
    let window = Rect(appKit: toolbar.panels[i].frame)
    let content = toolbar.capsuleContents[i].frame
    let rest = toolbar.capsuleFrames[i]
    return Rect(
      x: window.x + content.minX + ToolbarPanel.horizontalBleed, y: window.y + content.minY + ToolbarPanel.verticalBleed,
      width: rest.width, height: rest.height)
  }
  func gathered(_ i: Int, side: ToolbarSide) -> Rect {
    let frames = toolbar.capsuleFrames
    return ToolbarMotion().frame(resting: frames[i], pivotX: frames[1].midX, side: side)
  }
  func close(_ a: Rect, _ b: Rect) -> Bool {
    abs(a.x - b.x) < 0.01 && abs(a.y - b.y) < 0.01 && a.width == b.width && a.height == b.height
  }
  var firstX: Double?
  for side in [ToolbarSide.above, .below, .inside] {
    show(side)
    let windows = toolbar.panels
    let initial = windows.map(\.frame)
    let frame = initial[0]
    check(
      windows.count == 3 && Set(windows.map(\.windowNumber)).isSubset(of: toolbar.ownWindowIDs),
      "all three capsule windows belong to overlay")
    guard let layout = toolbar.placement else {
      check(false, "toolbar has initial placement")
      return
    }
    check(
      layout.side == side && layout.frame.width > 240 && toolbar.motions.allSatisfy { $0.opacity == 0 },
      "measured hidden first frame for \(side)")
    if let firstX { check(frame.midX > firstX + 200, "reopening follows new horizontal anchor") } else { firstX = frame.midX }
    check(windows.indices.allSatisfy { close(drawn($0), gathered($0, side: side)) }, "capsules start gathered towards the bar for \(side)")
    var stable = true
    var intermediate = false
    var fractional = false
    var drawnPath = true
    let finished = wait(3) {
      stable =
        stable && toolbar.placement == layout
        && windows.indices.allSatisfy { i in
          windows[i].frame == initial[i] && !windows[i].isKeyWindow && abs(windows[i].alphaValue - toolbar.motions[i].opacity) < 0.002
        }
      drawnPath =
        drawnPath
        && windows.indices.allSatisfy { i in
          let frames = toolbar.capsuleFrames
          let expected = toolbar.motions[i].frame(resting: frames[i], pivotX: frames[1].midX, side: side)
          let room = Rect(appKit: windows[i].frame)
          let now = drawn(i)
          return close(now, expected) && room.x <= now.x && room.y <= now.y && now.maxX <= room.maxX && now.maxY <= room.maxY
        }
      fractional = fractional || toolbar.capsuleContents.contains { $0.frame.minX.rounded() != $0.frame.minX }
      intermediate = intermediate || toolbar.motions.contains { $0.opacity > 0 && $0.opacity < 1 }
      return toolbar.motions.allSatisfy { $0.isSettled && $0.opacity == 1 }
    }
    check(
      finished != nil && stable && intermediate, "windows stay put, keep their alpha in step and never take focus for \(side)")
    check(drawnPath && (side == .inside || fractional), "content follows the three-way path at fractional points for \(side)")
    check(
      windows.indices.allSatisfy { i in
        let room = Rect(appKit: windows[i].frame)
        let rest = toolbar.capsuleFrames[i]
        return close(drawn(i), rest) && rest.x - room.x >= ToolbarPanel.horizontalBleed
          && room.maxX - rest.maxX >= ToolbarPanel.horizontalBleed
          && rest.y - room.y >= 32 && room.maxY - rest.maxY >= 32
      },
      "capsules come to rest at their layout with room for travel and shadow")
    toolbar.hide()
    check(
      toolbar.panel.isVisible && !toolbar.isVisible && wait(2) { windows.allSatisfy { !$0.isVisible } } != nil,
      "animated dismissal removes panel")
  }
  toolbar.accessibilityForCheck = (false, true)
  show(.above)
  func midFlight(_ motion: ToolbarMotion) -> Bool { motion.opacity > 0.15 && motion.opacity < 0.85 }
  check(wait(2) { midFlight(toolbar.motions[0]) } != nil, "opaque toolbar enters progressively")
  let entering = toolbar.motions[0].spring
  toolbar.hide()
  check(
    toolbar.motions[0].spring.value == entering.value && toolbar.motions[0].spring.velocity == entering.velocity,
    "dismissal retains entrance velocity")
  check(wait(2) { toolbar.motions[0].spring.velocity < 0 && toolbar.motions[0].opacity > 0 } != nil, "toolbar reverses before disappearing")
  let exiting = toolbar.motions[0].spring
  show(.above)
  check(
    toolbar.motions[0].spring.value == exiting.value && toolbar.motions[0].spring.velocity == exiting.velocity,
    "reopening retains exit velocity")
  check(wait(2) { toolbar.motions.allSatisfy { $0.isSettled } } != nil && toolbar.panel.isVisible, "no delayed orderOut after reopening")
  toolbar.setStylePopoverOpen(true)
  let cardWindow = toolbar.popoverPanel.frame
  check(toolbar.popoverMotion.opacity == 0 && wait(2) { midFlight(toolbar.popoverMotion) } != nil, "popover starts hidden and fades in")
  check(toolbar.popoverPanel.frame == cardWindow, "style card slides inside a window that stays put")
  toolbar.setStylePopoverOpen(false)
  check(wait(2) { toolbar.popoverMotion.spring.velocity < 0 && toolbar.popoverMotion.opacity > 0 } != nil, "popover reverses in flight")
  toolbar.setStylePopoverOpen(true)
  check(
    wait(2) { toolbar.popoverMotion.isSettled } != nil && toolbar.popoverPanel.isVisible && !toolbar.popoverPanel.isKeyWindow,
    "popover survives interruption without taking focus")
  let outgoing = toolbar.panel
  show(.above, mode: .adjust)
  check(
    outgoing.isVisible && toolbar.panel !== outgoing && toolbar.motions[0].opacity == 0, "adjust enters separately from outgoing hover row")
  check(
    wait(2) { !outgoing.isVisible && !toolbar.popoverPanel.isVisible && toolbar.motions[0].isSettled } != nil,
    "mode switch removes outgoing windows")
  // The notice comes and goes after plain adjusting, as when OCR finds static text, and never takes over the controls.
  func adjust(notice: String?) {
    toolbar.show(
      mode: .adjust, bar: Rect(x: screen.midX - 360, y: screen.midY, width: 720, height: 80),
      screen: screen, playerBounds: screen, anchorX: nil, adjustNotice: notice)
  }
  let controls = toolbar.panels
  let controlWidths = toolbar.capsuleFrames.map(\.width)
  let controlLabels = [[String(localized: "Redraw Area"), String(localized: "Reset to Default")], [String(localized: "Done")]]
  /// Each visible capsule reads out exactly its own text or buttons, with the width that content needs.
  func adjustCapsules(notice: String?) -> (ok: Bool, detail: String) {
    let expected = (notice.map { [[$0]] } ?? []) + controlLabels
    let everything = Set(expected.flatMap { $0 } + ["Notice", "Another notice"])
    let windows = toolbar.panels
    let widths = toolbar.capsuleFrames.map(\.width)
    let found = windows.map { window in everything.filter { containsLabel($0, in: window) } }
    let ok =
      windows.count == expected.count && widths.count == expected.count && windows.allSatisfy(\.isVisible)
      && zip(found, expected).allSatisfy { $0 == Set($1) }
      && Array(windows.suffix(2)) == controls && Array(widths.suffix(2)) == controlWidths
      && widths.allSatisfy { $0 >= 44 }
    return (ok, zip(widths, found).map { "\(Int($0)) \($1.sorted())" }.joined(separator: "; "))
  }
  check(
    controls.count == 2 && wait(1) { adjustCapsules(notice: nil).ok } != nil, "plain adjusting shows redraw, reset and done",
    adjustCapsules(notice: nil).detail)
  adjust(notice: "Notice")
  check(
    controls.count == 2 && toolbar.panels.count == 3
      && toolbar.panels.allSatisfy { $0.isVisible && toolbar.ownWindowIDs.contains($0.windowNumber) },
    "adjust notice has its own window")
  check(
    wait(1) { adjustCapsules(notice: "Notice").ok } != nil, "a notice after plain adjusting keeps redraw and reset",
    adjustCapsules(notice: "Notice").detail)
  let notice = toolbar.panel
  adjust(notice: nil)
  check(!notice.isVisible && toolbar.panels == controls, "removing the notice keeps the two controls")
  check(
    wait(1) { adjustCapsules(notice: nil).ok } != nil, "removing the notice leaves no empty capsule",
    adjustCapsules(notice: nil).detail)
  adjust(notice: "Another notice")
  check(
    toolbar.panel === notice && wait(1) { adjustCapsules(notice: "Another notice").ok } != nil,
    "a later notice returns to the notice capsule", adjustCapsules(notice: "Another notice").detail)
  toolbar.hide(immediate: true)

  // Mid-flight clicks land on what is drawn: the capsule where it is now, the video where it will be.
  toolbar.accessibilityForCheck = (false, false)
  toolbar.manualClockForCheck = true
  show(.above)
  var elapsed = 0.0
  while toolbar.motions[1].spring.value < 0.5 {
    toolbar.advanceForCheck(by: 1.0 / 240)
    elapsed += 1.0 / 240
  }
  spin(0.1)
  let now = drawn(1)
  let rest = toolbar.capsuleFrames[1]
  func hit(_ p: Point) -> Int {
    NSWindow.windowNumber(at: Rect(x: p.x, y: p.y, width: 0, height: 0).appKit.origin, belowWindowWithWindowNumber: 0)
  }
  let hitNow = hit(Point(x: now.midX, y: now.midY))
  let hitVacated = hit(Point(x: rest.midX, y: rest.y + 1))
  check(
    now.y - rest.y > 8 && hitNow == toolbar.panels[1].windowNumber && !toolbar.ownWindowIDs.contains(hitVacated),
    "mid-flight clicks follow the drawn capsule", "offset \(now.y - rest.y), hit \(hitNow) vacated \(hitVacated)")
  toolbar.hide(immediate: true)

  // Keep the manual clock: a delayed display callback advances the spring by at most 40 ms.
  let frameDuration = 1.0 / 120
  var settleTimes: [ToolbarAnimationSpeed: Double] = [:]
  for speed in ToolbarAnimationSpeed.allCases {
    toolbar.animationSpeed = speed
    show(.above)
    for frame in 1...(3 * 120) {
      toolbar.advanceForCheck(by: frameDuration)
      if toolbar.motions.allSatisfy({ $0.isSettled && $0.opacity == 1 }) {
        settleTimes[speed] = Double(frame) * frameDuration
        break
      }
    }
    toolbar.setStylePopoverOpen(true)
    check(
      toolbar.motions.allSatisfy { $0.timing == speed.timing && $0.spring.duration == speed.timing.enterDuration }
        && toolbar.popoverMotion.timing == speed.timing && toolbar.popoverMotion.spring.duration == speed.timing.popoverEnterDuration,
      "\(speed) speed drives the capsules and the style card")
    toolbar.hide(immediate: true)
  }
  check(
    (settleTimes[.snappy] ?? 9) < (settleTimes[.standard] ?? 0) && (settleTimes[.standard] ?? 9) < (settleTimes[.gentle] ?? 0)
      && (settleTimes[.snappy] ?? 9) < 0.4,
    "faster speeds settle sooner",
    settleTimes.map { "\($0.key) \(Int(($0.value) * 1000)) ms" }.sorted().joined(separator: ", "))
  toolbar.animationSpeed = .default
  toolbar.manualClockForCheck = false

  toolbar.accessibilityForCheck = (true, true)
  show(.above)
  toolbar.setStylePopoverOpen(true)
  check(
    toolbar.motions.allSatisfy { $0.isSettled && $0.opacity == 1 } && toolbar.popoverMotion.opacity == 1,
    "reduce motion skips delay and spring")
  toolbar.hide()
  check(!toolbar.panel.isVisible && !toolbar.popoverPanel.isVisible, "reduce motion removes panels synchronously")
}

@MainActor func runChecks() {
  let app = NSApplication.shared
  app.setActivationPolicy(.accessory)
  app.finishLaunching()
  // SwiftUI only describes its views when an assistive app asks, which the checks stand in for.
  app.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
  let defaults = UserDefaults(suiteName: "submist-checks")!
  defaults.removePersistentDomain(forName: "submist-checks")
  let preferences = AppPreferences(defaults: defaults)
  let capture = FakeCapture()
  func makePermission() -> ScreenCapturePermission {
    ScreenCapturePermission(preferences: preferences, defaults: defaults, system: capture.system)
  }
  let manager = BlurManager(screenCapture: makePermission(), defaults: defaults)
  let screen = NSScreen.screens[0].frame
  let player = Stand(screen.maxX - 900, 160, 800, 450, "player")
  // orderFrontRegardless alone can leave another app above the stand-in when the picker closes.
  player.send("front")
  check(
    wait(2) { NSWorkspace.shared.frontmostApplication?.processIdentifier == player.process.processIdentifier } != nil,
    "player is foreground before drawing")
  spin(0.6)  // windows grow while they open

  // Drawing
  let frame = player.window!.frame
  let wanted = Rect(x: frame.x + 100, y: frame.y + 360, width: 600, height: 70)
  manager.drawArea()
  check(manager.picker.panels.count == NSScreen.screens.count, "drawing covers every screen")
  let sheet = manager.picker.panels[0]
  let corner = wanted.appKit
  drag(sheet, NSPoint(x: corner.minX, y: corner.minY), NSPoint(x: corner.minX + 3, y: corner.minY + 2))
  check(manager.blurs.isEmpty && !manager.picker.panels.isEmpty, "a plain click does not create a blur")
  drag(sheet, NSPoint(x: corner.minX, y: corner.maxY), NSPoint(x: corner.maxX, y: corner.minY))
  check(manager.blurs.count == 1 && manager.picker.panels.isEmpty, "dragging creates a blur")
  guard let blur = manager.blurs.first else {
    player.process.terminate()
    exit(1)
  }
  let panel = blur.panel
  func visibleArea() -> Rect {
    let m = (panel.frame.width - blur.area.resolved(in: player.window!.frame).width) / 2
    return Rect(appKit: panel.frame.insetBy(dx: m, dy: m))
  }
  report = {
    let blurs = manager.blurs.count
    print("        blurs \(blurs), visible \(panel.isVisible) at \(Rect(appKit: panel.frame)), app running \(blur.isRunning)")
    print("        player process \(player.process.isRunning), window \(player.window.map { "\($0)" } ?? "none")")
  }
  spin(0.3)
  check(near(visibleArea(), wanted), "the blur is where it was drawn", "\(visibleArea())")
  check(panel.ignoresMouseEvents, "clicks go through to the video")
  manager.drawArea()
  let escape = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: manager.picker.panels[0].windowNumber, context: nil,
    characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
  check(manager.picker.panels.contains { $0.isKeyWindow }, "drawing listens to the keyboard")
  manager.picker.panels[0].sendEvent(escape)
  check(manager.picker.panels.isEmpty && manager.blurs.count == 1, "escape cancels drawing")

  // Order
  func order() -> (blur: Int?, player: Int?) {
    let l = WindowList.onScreen()
    return (
      l.firstIndex { $0.id == panel.windowNumber },
      l.firstIndex { $0.owner == Int(player.process.processIdentifier) && $0.frame.height > 150 }
    )
  }
  func covered() -> Bool {
    let o = order()
    return o.blur != nil && o.player != nil && o.blur! < o.player!
  }
  // Closing the picker is synchronous in AppKit, but its window order may still be changing.
  check(wait(2) { panel.level == .floating && covered() } != nil, "unobstructed player starts covered before clicks")
  var exposed = 0
  var samples = 0
  for _ in 0..<12 {
    player.send("front")
    let t = Date()
    while Date().timeIntervalSince(t) < 0.25 {
      spin(0.006)
      samples += 1
      if !covered() { exposed += 1 }
    }
  }
  check(exposed == 0, "clicking the player never uncovers the subtitles", "\(exposed) of \(samples) samples")

  // Cost while a video plays and nothing moves
  func cpu() -> Double {
    var u = rusage()
    getrusage(RUSAGE_SELF, &u)
    return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
  }
  // Measure a single playing window before building the settings and permission galleries.
  // Require continuous coverage beyond the 0.4 s fast-tracking period, without selecting samples by CPU usage.
  var stableSince = ProcessInfo.processInfo.systemUptime
  check(
    wait(5) {
      let now = ProcessInfo.processInfo.systemUptime
      if NSWorkspace.shared.frontmostApplication?.processIdentifier != player.process.processIdentifier
        || !covered() || panel.peekVisibility != 1 || blur.hoverMachine.phase != .idle
      {
        stableSince = now
      }
      return now - stableSince >= 1
    } != nil, "player is foreground, covered and idle before CPU measurement")
  let start = ProcessInfo.processInfo.systemUptime
  let c0 = cpu()
  spin(8)
  let used = cpu() - c0
  let elapsed = ProcessInfo.processInfo.systemUptime - start
  let load = used / elapsed * 100
  check(load < 3, "uses little CPU when nothing moves", String(format: "%.2f%% over %.2f s", load, elapsed))
  check(covered() && panel.peekVisibility == 1, "player remains covered after CPU measurement")

  let chat = Stand(screen.maxX - 500, 120, 360, 420, "chat")
  chat.send("front")
  spin(0.6)
  func chatOnTop() -> Bool {
    let l = WindowList.onScreen()
    guard let c = l.firstIndex(where: { $0.owner == Int(chat.process.processIdentifier) && $0.frame.height > 150 }), let b = order().blur
    else { return false }
    return c < b
  }
  check(chatOnTop() && covered(), "a chat window stays clear, the player stays covered")
  var gaps: [Double] = []
  for _ in 0..<5 {
    player.send("front")
    var since: Date?
    let t = Date()
    while Date().timeIntervalSince(t) < 0.5 {
      spin(0.003)
      if !covered() {
        since = since ?? Date()
      } else if let s = since {
        gaps.append(Date().timeIntervalSince(s) * 1000)
        since = nil
      }
    }
    if since != nil { gaps.append(9999) }
    chat.send("front")
    spin(0.4)
  }
  // The middle value, because one slow moment on a busy Mac is not the app's fault. CI machines are several times slower:
  // there this only catches a blur that stays away.
  let usual = gaps.isEmpty ? 0 : gaps.sorted()[gaps.count / 2]
  let limit = ProcessInfo.processInfo.environment["CI"] == nil ? 40.0 : 300
  check(
    usual < limit && (gaps.max() ?? 0) < 300, "switching back from chat uncovers the subtitles only for a moment",
    "ms: \(gaps.map { Int($0) })")
  chat.process.terminate()
  player.send("front")
  spin(0.4)

  // Following
  player.send("move")
  _ = wait(1) { player.window!.frame.x != frame.x }
  let lag = wait(1) { near(visibleArea(), Rect(x: wanted.x - 70, y: wanted.y - 40, width: 600, height: 70)) }
  check(lag != nil, "follows the window when it moves", "after \(Int((lag ?? 9) * 1000)) ms")
  player.send("minimise")
  let gone = wait(3) { !panel.isVisible }
  check(gone != nil, "disappears when the player is minimised")
  spin(0.8)
  player.send("restore")
  check(wait(3) { panel.isVisible && covered() } != nil, "comes back when it is restored")
  // Restoring does not activate the stand-in, so on a busy desktop another app's window can stay over the bar.
  player.send("front")
  spin(0.6)

  // Adjusting
  let before = visibleArea()
  blur.isAdjusting = true
  spin(0.3)
  guard let handle = blur.adjustPanel else {
    check(false, "adjusting shows a frame")
    player.process.terminate()
    exit(1)
  }
  check(handle.isVisible && !handle.ignoresMouseEvents, "adjusting shows a frame that takes the mouse")
  let c = before.appKit
  drag(handle, NSPoint(x: c.midX, y: c.midY), NSPoint(x: c.midX - 40, y: c.midY + 30))
  spin(0.2)
  check(
    near(visibleArea(), Rect(x: before.x - 40, y: before.y - 30, width: before.width, height: before.height)), "dragging inside moves it")
  let d = visibleArea().appKit
  drag(handle, NSPoint(x: d.maxX, y: d.minY), NSPoint(x: d.maxX - 100, y: d.minY - 20))
  spin(0.2)
  check(
    near(visibleArea(), Rect(x: before.x - 40, y: before.y - 30, width: before.width - 100, height: before.height + 20)),
    "dragging a corner resizes it")

  // Adjust toolbar, outer handle hit-testing, accessibility, keyboard nudging, center snapping, rubber-band bounce-back, default reset, and click-outside done
  func hitWindow(corePoint p: Point) -> Int {
    let pt = Rect(x: p.x, y: p.y, width: 0, height: 0).appKit.origin
    return NSWindow.windowNumber(at: pt, belowWindowWithWindowNumber: 0)
  }
  check(blur.toolbarPanel.isVisible, "adjusting shows the adjust toolbar")
  check(handle.contentView?.isAccessibilityElement() == true, "adjust view is exposed as an accessibility element")
  check(wait(0.8) { panel.adjustProgress == 1 } != nil, "entering adjust softens the blur")
  spin(0.5)
  let adjArea = visibleArea()
  let topCenterHit = hitWindow(corePoint: Point(x: adjArea.midX, y: adjArea.y - 8))
  let bottomOuterHit = hitWindow(corePoint: Point(x: adjArea.midX, y: adjArea.maxY + 8))
  let leftOuterHit = hitWindow(corePoint: Point(x: adjArea.x - 8, y: adjArea.midY))
  let rightOuterHit = hitWindow(corePoint: Point(x: adjArea.maxX + 8, y: adjArea.midY))
  let topLeftCornerHit = hitWindow(corePoint: Point(x: adjArea.x - 11, y: adjArea.y - 11))
  let bottomRightCornerHit = hitWindow(corePoint: Point(x: adjArea.maxX + 11, y: adjArea.maxY + 11))
  check(
    topCenterHit == handle.windowNumber && bottomOuterHit == handle.windowNumber && leftOuterHit == handle.windowNumber
      && rightOuterHit == handle.windowNumber,
    "adjust outer edge reach (including top-center handle under toolbar) lands on adjust panel",
    "got \(topCenterHit), \(bottomOuterHit), \(leftOuterHit), \(rightOuterHit) vs handle \(handle.windowNumber)")
  check(
    topLeftCornerHit == handle.windowNumber && bottomRightCornerHit == handle.windowNumber,
    "adjust outer corner reach lands on adjust panel",
    "got \(topLeftCornerHit), \(bottomRightCornerHit) vs handle \(handle.windowNumber)")
  let beforeNudge = visibleArea()
  func sendArrow(_ keyCode: UInt16, shift: Bool = false) {
    let e = NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: shift ? [.shift] : [], timestamp: 0, windowNumber: handle.windowNumber,
      context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode)!
    handle.sendEvent(e)
  }
  sendArrow(124)  // Right 1 pt
  sendArrow(126, shift: true)  // Up 10 pt
  spin(0.1)
  check(
    near(visibleArea(), Rect(x: beforeNudge.x + 1, y: beforeNudge.y - 10, width: beforeNudge.width, height: beforeNudge.height)),
    "arrow keys nudge 1 pt and Shift+arrow nudges 10 pt")

  // Dragging near the horizontal center snaps to the player's center.
  let pFrame = player.window!.frame
  let snapStart = visibleArea()
  let snapStartAppKit = snapStart.appKit
  let dxToNearCenter = (pFrame.midX - snapStart.midX) - 3.0
  drag(
    handle, NSPoint(x: snapStartAppKit.midX, y: snapStartAppKit.midY),
    NSPoint(x: snapStartAppKit.midX + dxToNearCenter, y: snapStartAppKit.midY))
  spin(0.2)
  check(abs(visibleArea().midX - pFrame.midX) < 1.5, "dragging near center snaps to the player midpoint")

  // Rubber-band overdrag past left edge bounces back inside the player window.
  let overStart = visibleArea().appKit
  drag(handle, NSPoint(x: overStart.midX, y: overStart.midY), NSPoint(x: overStart.midX - 500, y: overStart.midY))
  check(wait(1.0) { abs(visibleArea().x - pFrame.x) < 1.5 } != nil, "overdrag bounces back inside the player bounds")

  // Reset to default position matches RelativeArea.defaultArea.
  blur.resetToDefaultPosition()
  spin(0.15)
  check(near(visibleArea(), RelativeArea.defaultArea(in: pFrame)), "reset restores the default subtitle position")

  // Clicking outside the blur bar and adjust toolbar finishes adjusting.
  blur.handlePointerClicked(Point(x: pFrame.x + 10, y: pFrame.y + 10))
  spin(0.35)
  check(!blur.isAdjusting && !handle.isVisible && !blur.toolbarPanel.isVisible, "clicking outside finishes adjusting")
  check(wait(0.8) { panel.adjustProgress == 0 } != nil, "exiting adjust restores full blur")

  // Hover toolbar timing, focus preservation, style popover, close-preserving-position, and blocked-by-window suppression
  let hoverArea = visibleArea()
  let hoverPt = Point(x: hoverArea.midX, y: hoverArea.midY)
  check(
    manager.toolbarPreferences == ToolbarPreferences() && blur.toolbarPreferences == manager.toolbarPreferences
      && blur.hoverMachine.showDelay == 0.25 && blur.toolbarPanel.animationSpeed == .snappy,
    "hover toolbar defaults to following the pointer after 0.25 s with snappy motion")
  let t0 = ProcessInfo.processInfo.systemUptime
  blur.handlePointerMoved(hoverPt, now: t0)
  blur.advanceHover(to: t0 + 0.10)
  check(blur.hoverMachine.phase == .idle, "no hint before 0.11 s")
  blur.advanceHover(to: t0 + 0.12)
  check(blur.hoverMachine.phase == .hint && !blur.toolbarPanel.isVisible, "hovering 0.11 s triggers border hint without toolbar")
  blur.advanceHover(to: t0 + 0.26)
  spin(0.4)
  check(
    blur.hoverMachine.phase.isVisible && blur.toolbarPanel.isVisible && blur.toolbarPanel.panel.isVisible,
    "hovering 0.25 s shows the hover toolbar")
  check(
    !blur.toolbarPanel.panel.isKeyWindow && !panel.isKeyWindow,
    "hover toolbar never steals keyboard focus from the player")

  // WindowServer hit-testing: buttons land on toolbar, surrounding transparent margins and group gaps pass through to player.
  let playerWindowID = player.window!.id
  if let tb = blur.toolbarPanel.visibleToolbarFrame, let peekRect = blur.toolbarPanel.peekButtonFrame,
    let group1 = blur.toolbarPanel.firstGroupFrame
  {
    let hitPeekBtn = hitWindow(corePoint: Point(x: peekRect.midX, y: peekRect.midY))
    let hitAbove = hitWindow(corePoint: Point(x: tb.midX, y: tb.y - 12))
    let hitLeft = hitWindow(corePoint: Point(x: tb.x - 8, y: tb.midY))
    let hitRight = hitWindow(corePoint: Point(x: tb.maxX + 8, y: tb.midY))
    let hitBelowBarTop = hitWindow(corePoint: Point(x: tb.midX, y: hoverArea.y + 4))
    let hitGroupGap = hitWindow(corePoint: Point(x: group1.maxX + 4, y: tb.midY))
    let capsules = blur.toolbarPanel.panels
    let frames = blur.toolbarPanel.capsuleFrames
    let width = frames.reduce(16.0) { $0 + $1.width }
    check(
      frames.count == 3 && abs(width - tb.width) < 2 && abs(frames[2].maxX - frames[0].x - tb.width) < 2,
      "capsule widths and gaps match layout after mode switch")
    for (window, frame) in zip(capsules, frames) {
      check(hitWindow(corePoint: Point(x: frame.midX, y: tb.midY)) == window.windowNumber, "each capsule receives clicks at its center")
    }
    let secondGap = frames[2].x - 4
    check(hitWindow(corePoint: Point(x: secondGap, y: tb.midY)) == playerWindowID, "second gap passes clicks to player")
    check(
      hitPeekBtn == blur.toolbarPanel.panel.windowNumber,
      "clicking a toolbar button lands on the toolbar panel",
      "got \(hitPeekBtn) vs toolbar \(blur.toolbarPanel.panel.windowNumber)")
    check(
      hitAbove == playerWindowID && hitLeft == playerWindowID && hitRight == playerWindowID && hitBelowBarTop == playerWindowID
        && hitGroupGap == playerWindowID,
      "transparent areas and gaps around the toolbar pass clicks through to the player",
      "got above:\(hitAbove) left:\(hitLeft) right:\(hitRight) barTop:\(hitBelowBarTop) gap:\(hitGroupGap) vs player \(playerWindowID)")
  } else {
    check(false, "toolbar and peek button reported screen frames")
  }

  // Style popover opens without taking focus, captures interior hits, and lets exterior margins pass through.
  blur.toolbarPanel.triggerStylePopoverForCheck(true)
  // Opening re-samples the physical cursor, which can start the 0.5 s leave timer.
  // Continue the synthetic hover inside the popover while WindowServer updates its hit regions.
  if let pop = blur.toolbarPanel.visiblePopoverFrame {
    blur.handlePointerMoved(Point(x: pop.midX, y: pop.midY))
  }
  check(
    blur.toolbarPanel.isStylePopoverOpen && blur.toolbarPanel.popoverPanel.isVisible && !blur.toolbarPanel.popoverPanel.isKeyWindow,
    "style popover opens without taking focus")
  if let pop = blur.toolbarPanel.visiblePopoverFrame {
    var hitPopIn = 0
    var hitPopOut = 0
    check(
      wait(2) {
        hitPopIn = hitWindow(corePoint: Point(x: pop.midX, y: pop.midY))
        hitPopOut = hitWindow(corePoint: Point(x: pop.x - 10, y: pop.midY))
        return blur.toolbarPanel.visiblePopoverFrame == pop && !blur.toolbarPanel.popoverPanel.isKeyWindow
          && hitPopIn == blur.toolbarPanel.popoverPanel.windowNumber && hitPopOut == playerWindowID
      } != nil,
      "style popover receives interior clicks and passes exterior transparent pixels through",
      "in:\(hitPopIn) out:\(hitPopOut) popover:\(blur.toolbarPanel.popoverPanel.windowNumber) player:\(playerWindowID)")
  } else {
    check(false, "style popover reported screen frame")
  }
  blur.toolbarPanel.triggerStylePopoverForCheck(false)
  check(wait(2) { !blur.toolbarPanel.popoverPanel.isVisible } != nil, "style popover finishes closing")

  // The hover toolbar settings apply at once to the open blur, and the warm-up already sits where the toolbar will show.
  func dismissHover() {
    let now = ProcessInfo.processInfo.systemUptime
    blur.handlePointerMoved(Point(x: hoverArea.x - 80, y: hoverArea.y - 80), now: now)
    blur.advanceHover(to: now + 0.6)
    _ = wait(1) { !blur.toolbarPanel.panel.isVisible }
  }
  // Steps the hover clock without spinning, so the real hover timer cannot run ahead of it.
  func dwell(at point: Point, delay: Double) -> (warm: [NSRect], shown: [NSRect], early: Bool, toolbar: Rect?) {
    dismissHover()
    let start = ProcessInfo.processInfo.systemUptime
    blur.handlePointerMoved(point, now: start)
    blur.advanceHover(to: start + delay * 0.6)
    let warm = blur.toolbarPanel.panels.filter(\.isVisible).map(\.frame)
    blur.advanceHover(to: start + delay - 0.01)
    let early = blur.toolbarPanel.isVisible
    blur.advanceHover(to: start + delay + 0.001)
    let shown = blur.toolbarPanel.panels.map(\.frame)
    _ = wait(1) { blur.toolbarPanel.motions.allSatisfy(\.isSettled) }
    return (warm, shown, early, blur.toolbarPanel.visibleToolbarFrame)
  }
  let leftPoint = Point(x: hoverArea.x + 90, y: hoverArea.midY)
  let followed = dwell(at: leftPoint, delay: 0.25)
  manager.toolbarPreferences.alignment = .center
  let centered = dwell(at: leftPoint, delay: 0.25)
  check(
    defaults.string(forKey: "toolbarAlignment") == "center" && blur.toolbarPreferences.alignment == .center,
    "toolbar position setting persists and reaches the open blur")
  if let a = followed.toolbar, let b = centered.toolbar {
    check(
      abs(b.midX - hoverArea.midX) < 1 && a.midX < b.midX - 40 && a.y == b.y,
      "centered toolbar sits over the middle of the bar, the default follows the pointer",
      "follow \(Int(a.midX)) centered \(Int(b.midX)) bar \(Int(hoverArea.midX))")
  } else {
    check(false, "both alignments show the toolbar")
  }
  if #available(macOS 26, *) {
    check(
      followed.warm.count == 3 && followed.warm == followed.shown && centered.warm == centered.shown,
      "glass warms up exactly where the toolbar then appears, for both positions")
  }
  manager.toolbarPreferences.alignment = .followPointer
  for delay in [ToolbarHoverDelay.long, .short, .medium] {
    manager.toolbarPreferences.hoverDelay = delay
    let result = dwell(at: hoverPt, delay: delay.seconds)
    check(
      blur.hoverMachine.showDelay == delay.seconds && !result.early && result.toolbar != nil
        && defaults.string(forKey: "toolbarHoverDelay") == delay.rawValue,
      "\(delay) hover delay shows the toolbar after \(delay.seconds) s, not before")
  }
  manager.toolbarPreferences.animationSpeed = .gentle
  check(
    blur.toolbarPanel.animationSpeed == .gentle && defaults.string(forKey: "toolbarAnimationSpeed") == "gentle",
    "animation speed setting reaches the open toolbar")
  manager.toolbarPreferences.animationSpeed = .snappy
  dismissHover()
  _ = dwell(at: hoverPt, delay: 0.25)

  // Real Hold-to-Peek button press works with 1 blur, with 2 active blurs, and when the second blur is hidden.
  func pressAndReleasePeekButton(_ label: String) {
    // Ensure toolbar is freshly shown (move outside & re-enter if idle-parked on slower machines).
    if !blur.toolbarPanel.isVisible {
      let now = ProcessInfo.processInfo.systemUptime
      blur.handlePointerMoved(Point(x: hoverArea.x - 50, y: hoverArea.y - 50), now: now)
      blur.handlePointerMoved(hoverPt, now: now + 0.01)
      blur.advanceHover(to: now + 0.43)
      spin(0.45)
    }
    guard let peekRect = blur.toolbarPanel.peekButtonFrame else {
      check(false, "peek button frame available (\(label))")
      return
    }
    let pt = Rect(x: peekRect.midX, y: peekRect.midY, width: 0, height: 0).appKit.origin
    mouse(.leftMouseDown, blur.toolbarPanel.panel, pt)
    spin(0.05)
    check(manager.isPeeking && wait(0.8) { panel.peekVisibility == 0 } != nil, "holding peek button opens blur (\(label))")
    check(wait(0.6) { blur.toolbarPanel.panels.map(\.alphaValue) == [1, 0.35, 0.35] } != nil, "peek dims only the other windows")
    mouse(.leftMouseUp, blur.toolbarPanel.panel, pt)
    spin(0.05)
    check(!manager.isPeeking && wait(1.0) { panel.peekVisibility == 1 } != nil, "releasing peek button closes blur (\(label))")
  }
  pressAndReleasePeekButton("single blur")

  let secondStand = Stand(screen.minX + 60, 160, 500, 340, "second")
  let secondFrame = secondStand.window!.frame
  manager.add(Rect(x: secondFrame.x + 60, y: secondFrame.y + 240, width: 380, height: 60))
  spin(0.25)
  check(manager.blurs.count == 2, "second app blur is added for multi-blur peek check")
  pressAndReleasePeekButton("two active blurs")
  if let secondBlur = manager.blurs.first(where: { $0 !== blur }) {
    secondBlur.isShown = false
    spin(0.2)
    pressAndReleasePeekButton("second blur closed")
    manager.remove(secondBlur)
  }
  secondStand.process.terminate()
  player.send("front")
  spin(0.3)

  // Keep toolbar open before testing blocked-by-window suppression.
  if !blur.toolbarPanel.isVisible {
    let now = ProcessInfo.processInfo.systemUptime
    blur.handlePointerMoved(hoverPt, now: now)
    blur.advanceHover(to: now + 0.42)
    spin(0.3)
  }

  // When another window covers the player's blur bar, the toolbar hides and will not appear on hover.
  let blocker = Stand(screen.maxX - 850, 120, 760, 460, "blocker")
  blocker.send("front")
  spin(0.5)
  check(!blur.toolbarPanel.isVisible, "toolbar hides when another window covers the player")
  let tBlocked = ProcessInfo.processInfo.systemUptime
  blur.handlePointerMoved(hoverPt, now: tBlocked)
  blur.advanceHover(to: tBlocked + 0.50)
  spin(0.15)
  check(!blur.toolbarPanel.isVisible, "hovering while covered by another window does not show toolbar")
  blocker.process.terminate()
  player.send("front")
  spin(0.5)

  // A window over where the toolbar would rest, clear of the bar, keeps away the toolbar and its warm-up glass too.
  do {
    let bar = blur.visibleArea
    let spot = blur.toolbarPanel.hoverLayout(
      bar: bar, screen: blur.toolbarScreen(), playerBounds: blur.currentPlayerFrame, anchorX: hoverPt.x
    ).frame
    let content = Rect(x: spot.x - 40, y: bar.y - 4 - 200, width: spot.width + 80, height: 200).appKit
    let shelf = Stand(content.minX, content.minY, content.width, content.height, "shelf")
    shelf.send("front")
    spin(0.5)
    let shelfFrame = shelf.window?.frame
    let result = dwell(at: hoverPt, delay: blur.hoverMachine.showDelay)
    check(
      shelfFrame.map { $0.overlaps(spot) && !$0.overlaps(bar) } == true && result.warm.isEmpty && !result.early
        && result.toolbar == nil && !blur.toolbarPanel.panels.contains(where: \.isVisible),
      "a window over the toolbar's spot keeps the toolbar and its warm-up away",
      "shelf \(shelfFrame.map { "\($0)" } ?? "none") spot \(spot) bar \(bar), warm \(result.warm.count)")
    shelf.process.terminate()
    player.send("front")
    spin(0.5)
  }

  // Close button hides this app's blur while preserving its saved area.
  let savedArea = blur.area
  blur.isShown = false
  spin(0.2)
  check(!panel.isVisible && manager.blurs.count == 1 && blur.area == savedArea, "closing hides the blur while preserving its position")
  blur.isShown = true
  spin(0.3)
  check(panel.isVisible && covered(), "re-enabling restores the blur at its saved position")

  // Global shortcuts: Carbon event handler, toggle, peek, interruption, conflicts and persistence
  check(manager.hotKeyIssues.isEmpty, "default global shortcuts register without conflict", "\(manager.hotKeyIssues)")
  func sendHotKeyEvent(_ action: HotKeyAction, on target: BlurManager = manager, kind: Int) {
    guard let id = target.hotKeyCarbonID(for: action) else { return }
    var event: EventRef?
    guard
      CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kind), 0, EventAttributes(kEventAttributeNone), &event) == noErr,
      let event
    else { return }
    var hotKeyID = EventHotKeyID(signature: 0x534D_5354, id: id)
    SetEventParameter(
      event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
      MemoryLayout<EventHotKeyID>.size, &hotKeyID)
    SendEventToEventTarget(event, GetEventDispatcherTarget())
    ReleaseEvent(event)
  }
  sendHotKeyEvent(.toggleBlur, kind: kEventHotKeyPressed)
  check(wait(1) { !manager.isEnabled && !panel.isVisible } != nil, "toggle hotkey event hides the panel")
  sendHotKeyEvent(.toggleBlur, kind: kEventHotKeyPressed)
  check(wait(1) { manager.isEnabled && panel.isVisible && covered() } != nil, "toggle hotkey event restores the panel")

  sendHotKeyEvent(.drawArea, kind: kEventHotKeyPressed)
  check(wait(1) { !manager.picker.panels.isEmpty } != nil, "draw area hotkey event starts area picker")
  if let pickerPanel = manager.picker.panels.first {
    let esc = NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: pickerPanel.windowNumber, context: nil,
      characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
    pickerPanel.sendEvent(esc)
  }
  check(manager.picker.panels.isEmpty, "escape cancels picker opened by draw area hotkey")

  sendHotKeyEvent(.peek, kind: kEventHotKeyPressed)
  check(manager.isPeeking, "peek hotkey press starts peeking")
  sendHotKeyEvent(.peek, kind: kEventHotKeyReleased)
  check(!manager.isPeeking, "peek hotkey release ends peeking")

  // If key-up is ever lost after modifiers are released, the watchdog clears peek automatically.
  sendHotKeyEvent(.peek, kind: kEventHotKeyPressed)
  check(manager.isPeeking, "peek hotkey press starts peeking before lost key-up")
  check(wait(0.5) { !manager.isPeeking } != nil, "watchdog ends peek when modifiers are no longer held")
  check(wait(1.2) { panel.peekVisibility == 1 && covered() } != nil, "blur closes after watchdog ends peek")

  for style in [BlurStyle.glass, .gaussian, .solid] {
    blur.style = style
    spin(0.2)
    manager.beginPeek(source: .hotKey)
    check(manager.isPeeking, "peeking (\(style.rawValue)) sets isPeeking")
    check(wait(1.0) { panel.peekVisibility == 0 } != nil, "peeking (\(style.rawValue)) opens the blur", "\(panel.peekVisibility)")
    manager.endPeek(source: .hotKey)
    check(!manager.isPeeking, "ending peek (\(style.rawValue)) clears isPeeking")
    check(
      wait(1.2) { panel.peekVisibility == 1 && covered() } != nil, "ending peek (\(style.rawValue)) restores the blur",
      "\(panel.peekVisibility)")
  }
  blur.style = .glass
  spin(0.2)

  // Interrupting peek mid-flight reverses cleanly back to full blur
  manager.beginPeek(source: .hotKey)
  spin(0.06)
  manager.endPeek(source: .hotKey)
  check(wait(1.2) { panel.peekVisibility == 1 && !manager.isPeeking && covered() } != nil, "interrupted peek closes cleanly")

  // Switching apps while peeking without receiving Carbon key-up does not leave peek stuck
  let otherApp = Stand(screen.maxX - 500, 120, 360, 420, "other")
  sendHotKeyEvent(.peek, kind: kEventHotKeyPressed)
  check(manager.isPeeking, "peek starts before app switch")
  otherApp.send("front")
  check(wait(0.6) { !manager.isPeeking } != nil, "app switch with dropped key-up clears peek without manual endPeek")
  otherApp.process.terminate()
  player.send("front")
  check(
    wait(1.2) { !manager.isPeeking && panel.peekVisibility == 1 && covered() } != nil, "blur is restored after returning from other app")

  // Shortcut validation, conflict preservation, reload, and persistence
  let invalid = HotKey(keyCode: 11, modifiers: [])
  let bareF17 = HotKey(keyCode: 64, modifiers: [])
  let reservedCmdW = HotKey(keyCode: 13, modifiers: [.command])
  check(manager.setHotKey(invalid, for: .toggleBlur)?.kind == .invalid, "rejects shortcut without primary modifier")
  check(manager.setHotKey(reservedCmdW, for: .toggleBlur)?.kind == .reserved, "rejects reserved common Command shortcut")
  check(manager.setHotKey(bareF17, for: .peek)?.kind == .invalid, "rejects bare function key for hold-to-peek")
  check(manager.setHotKey(bareF17, for: .toggleBlur) == nil, "allows bare function key for one-shot toggle")
  // Rejecting a conflict while an action is unset must not leave a sticky issue in hotKeyIssues.
  check(manager.setHotKey(nil, for: .drawArea) == nil, "clearing drawArea shortcut succeeds")
  check(
    manager.setHotKey(HotKeyBindings.standard.peek, for: .drawArea)?.kind == .duplicate(.peek),
    "rejects conflicting assignment for unset action")
  check(manager.hotKeyIssues[.drawArea] == nil, "rejected conflict on unset action leaves no persistent issue")
  manager.resetHotKeys()

  // Trying to bind toggleBlur to peek's key must reject AND keep the existing valid bindings across reloads.
  let defaultPeek = HotKeyBindings.standard.peek!
  check(manager.setHotKey(defaultPeek, for: .toggleBlur)?.kind == .duplicate(.peek), "rejects assigning peek key to toggle")
  check(manager.hotKeyBindings == .standard, "conflicting assignment preserves existing bindings in memory")
  check(HotKeys.loadBindings(from: defaults) == .standard, "conflicting assignment does not overwrite saved bindings")

  // Verify reload from the same UserDefaults keeps peek working as peek (not flipped into toggleBlur).
  manager.unregisterHotKeys()
  let reloaded = BlurManager(screenCapture: makePermission(), defaults: defaults)
  check(reloaded.hotKeyIssues.isEmpty, "reloaded manager has no duplicate issues after rejected conflict")
  check(reloaded.hotKeyBindings == .standard, "reloaded manager keeps original bindings")
  reloaded.add(visibleArea())
  sendHotKeyEvent(.peek, on: reloaded, kind: kEventHotKeyPressed)
  check(reloaded.isPeeking && reloaded.isEnabled, "reloaded peek key still peeks instead of toggling blur off")
  sendHotKeyEvent(.peek, on: reloaded, kind: kEventHotKeyReleased)
  check(!reloaded.isPeeking && reloaded.isEnabled, "reloaded peek key still releases cleanly")
  for b in reloaded.blurs { reloaded.remove(b) }
  reloaded.unregisterHotKeys()
  manager.resetHotKeys()

  let customToggle = HotKey(keyCode: 4, modifiers: [.option, .shift])  // ⌥⇧H
  let customPeek = HotKey(keyCode: 35, modifiers: [.option, .shift])  // ⌥⇧P
  check(manager.setHotKey(customToggle, for: .toggleBlur) == nil, "accepts custom toggle shortcut")
  check(manager.setHotKey(customToggle, for: .peek)?.kind == .duplicate(.toggleBlur), "detects duplicate shortcut")
  check(manager.hotKey(for: .peek) == defaultPeek, "duplicate peek assignment preserves previous peek shortcut")
  check(manager.setHotKey(customPeek, for: .peek) == nil, "accepts custom peek shortcut")
  let loaded = HotKeys.loadBindings(from: defaults)
  check(loaded.toggleBlur == customToggle && loaded.peek == customPeek, "persists customized shortcuts")

  let rival = HotKeys(onToggleBlur: {}, onPeekChange: { _ in })
  let contested = HotKey(keyCode: 40, modifiers: [.option, .shift])  // ⌥⇧K
  _ = rival.apply(HotKeyBindings(toggleBlur: contested, peek: nil, drawArea: nil, detectSubtitles: nil))
  check(manager.setHotKey(contested, for: .toggleBlur)?.kind == .appConflict, "detects conflict with another app")
  check(manager.hotKey(for: .toggleBlur) == customToggle, "app conflict preserves previous working shortcut")
  rival.unregisterAll()
  if HotKeys.hasSystemConflict(HotKey(keyCode: 21, modifiers: [.command, .shift])) {
    check(
      manager.setHotKey(HotKey(keyCode: 21, modifiers: [.command, .shift]), for: .toggleBlur)?.kind == .systemConflict,
      "detects conflict with a macOS system shortcut")
    check(manager.hotKey(for: .toggleBlur) == customToggle, "system conflict preserves previous working shortcut")
  }
  manager.resetHotKeys()
  check(manager.hotKeyIssues.isEmpty, "resetting shortcuts restores defaults cleanly")

  // Screen recording permission belongs to subtitle detection alone. Everything above, and every other window of the
  // app, has to work without so much as looking at it.
  let windows = AppWindows(manager: manager, preferences: preferences)
  windows.openOnboarding()
  let details: [(SettingsTab, String)] = [
    (.general, preferences.localized("Interface Language")),
    (.style, preferences.localized("Default Style for New Apps")),
    (.shortcuts, preferences.localized("Restore Defaults")),
    (.apps, preferences.localized("Remember blur by website")),
  ]
  for (tab, label) in details {
    windows.openSettings(tab: tab)
    check(
      wait(3) {
        settingsSidebar(in: windows.settingsWindow, preferences: preferences, selected: tab)
          && containsLabel(label, in: windows.settingsWindow)
      } != nil,
      "settings sidebar has 4 ordered sections and selects the matching detail", "\(tab): \(label)")
    windows.settingsWindow?.contentView?.layoutSubtreeIfNeeded()
    let minimum = windows.settingsWindow?.minSize ?? .zero
    let contentMinimum = windows.settingsWindow?.contentMinSize ?? .zero
    check(
      minimum.width >= 620 && minimum.height >= 460 && contentMinimum.width >= 620 && contentMinimum.height >= 460,
      "settings minimum survives layout", "\(tab): window \(minimum), content \(contentMinimum)")
  }
  checkSettingsSidebarRecovery(windows, preferences: preferences)
  check(
    !containsStaticText(preferences.localized("App settings could not be saved. Changes are temporary."), in: windows.settingsWindow),
    "healthy Apps settings show no profile error")
  windows.openSettings(tab: .general)
  let toolbarLabels = [
    preferences.localized("Hover Toolbar"), preferences.localized("Position"), preferences.localized("Hover Delay"),
    preferences.localized("Animation Speed"),
  ]
  check(
    wait(3) { toolbarLabels.allSatisfy { containsLabel($0, in: windows.settingsWindow) } } != nil,
    "general settings offer the hover toolbar position, delay and animation speed",
    toolbarLabels.filter { !containsLabel($0, in: windows.settingsWindow) }.joined(separator: ", "))
  let originalLanguage = preferences.language
  for language in [AppLanguage.simplifiedChinese, .english] {
    preferences.language = language
    check(
      wait(3) {
        windows.settingsWindow?.title == preferences.localized("General")
          && settingsSidebar(in: windows.settingsWindow, preferences: preferences, selected: .general)
          && containsLabel(preferences.localized("Interface Language"), in: windows.settingsWindow)
      } != nil,
      "open settings update the title, sidebar and controls together", language.rawValue)
  }
  preferences.language = originalLanguage
  // Switching the subtitle mask language in preferences must persist and never touch screen recording permission.
  manager.subtitleMaskLanguage = .chinese
  check(
    defaults.string(forKey: "subtitleMaskLanguage") == SubtitleMaskLanguage.chinese.rawValue,
    "subtitleMaskLanguage persists to UserDefaults")
  manager.subtitleMaskLanguage = .all
  for window in NSApp.windows where window.isVisible && window.styleMask.contains(.titled) { window.close() }
  check(
    capture.looked == 0 && capture.asked == 0 && capture.opened == 0,
    "drawing, blurring, shortcuts, toolbar, settings and the welcome guide never touch screen recording",
    "looked \(capture.looked), asked \(capture.asked), opened \(capture.opened)")

  var detected = 0
  func detect() {
    manager.ensureScreenCapturePermissionForOCR(onGranted: { detected += 1 })
    spin(0.4)
  }
  var guide: NSWindow? { manager.screenCapture.window }
  var page: ScreenCapturePermissionFlow.Page? { manager.screenCapture.flow.page }
  func pressGuide(_ label: String.LocalizationValue) -> Bool { press(preferences.localized(label), in: guide) }
  func cancelDrawing() -> Bool {
    guard let sheet = manager.picker.panels.first else { return false }
    sheet.cancelOperation(nil)
    sheet.contentView?.cancelOperation(nil)
    return manager.picker.panels.isEmpty
  }

  detect()
  check(
    guide?.isVisible == true && page == .explanation && capture.asked == 0 && detected == 0,
    "the first detection explains itself before macOS is asked for anything")
  let room = guide?.screen?.visibleFrame ?? .zero
  check(
    abs((guide?.frame.midX ?? 0) - room.midX) < 2 && (guide?.frame.height ?? 0) > 200, "the guide opens in the middle of the screen",
    "\(String(describing: guide?.frame)) in \(room)")
  check(
    pressGuide("Not Now") && guide == nil && manager.picker.panels.isEmpty && capture.asked == 0, "\"Not Now\" only closes the guide")
  detect()
  check(
    pressGuide("Draw Area Instead") && guide == nil && cancelDrawing() && capture.asked == 0 && detected == 0,
    "\"Draw Area Instead\" starts drawing without asking for anything")
  detect()
  guide?.performClose(nil)
  spin(0.3)
  check(
    guide == nil && page == nil && manager.picker.panels.isEmpty && capture.asked == 0, "the close button of the guide only closes it")
  func key(_ characters: String, _ code: UInt16) {
    guard let window = guide else { return }
    let event = NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
      isARepeat: false, keyCode: code)!
    _ = window.performKeyEquivalent(with: event)
    spin(0.3)
  }
  detect()
  key("\u{1b}", 53)
  check(guide == nil && capture.asked == 0, "Escape closes the guide")

  detect()
  key("\r", 36)
  check(
    capture.asked == 1 && page == .needsRestart && guide?.isVisible == true && manager.picker.panels.isEmpty && detected == 0,
    "Return continues, asks macOS once, and a \"no\" keeps the guide with nothing over the system's prompt",
    "asked \(capture.asked), page \(String(describing: page))")
  check(
    pressGuide("Open System Settings") && capture.opened == 1 && page == .needsRestart && detected == 0,
    "\"Open System Settings\" opens them", "opened \(capture.opened)")
  let askedSoFar = capture.asked
  detect()
  check(page == .needsRestart && capture.asked == askedSoFar, "detecting again in the same run asks for a restart, not again")
  check(pressGuide("Draw Area Instead") && guide == nil && cancelDrawing(), "and still offers drawing")

  // A new run of the app, which only has what was saved.
  let relaunched = makePermission()
  var drawn = 0
  relaunched.ensure(onGranted: { detected += 1 }, onFallbackToManualDraw: { drawn += 1 })
  spin(0.4)
  check(
    relaunched.flow.page == .denied && capture.asked == askedSoFar,
    "after a restart a refusal leads to System Settings, without asking again")
  check(
    press(preferences.localized("Draw Area Instead"), in: relaunched.window) && drawn == 1 && relaunched.window == nil,
    "and calls the fallback it was given")

  detect()
  capture.allowed = true
  detect()
  check(detected == 1 && guide == nil && page == nil, "allowing while the guide is open closes it and starts detection")
  detect()
  check(detected == 2 && guide == nil, "once allowed, detection starts at once and shows nothing")
  capture.allowed = false

  // Look at the picture too: every page of the guide, light and dark, in both languages.
  var gallery: [[CGImage]] = []
  let pictureDefaults = UserDefaults(suiteName: "submist-checks-guide")!
  for wanted in ScreenCapturePermissionFlow.Page.allCases {
    var row: [CGImage] = []
    for language in [AppLanguage.english, .simplifiedChinese] {
      for appearance in [NSAppearance.Name.aqua, .darkAqua] {
        preferences.language = language
        pictureDefaults.removePersistentDomain(forName: "submist-checks-guide")
        pictureDefaults.set(wanted == .denied, forKey: "hasRequestedScreenCapture")
        let shown = ScreenCapturePermission(preferences: preferences, defaults: pictureDefaults, system: FakeCapture().system)
        shown.ensure(onGranted: {}, onFallbackToManualDraw: {})
        shown.window?.appearance = NSAppearance(named: appearance)
        if wanted == .needsRestart { shown.send(.continueChosen) }
        spin(0.4)
        if let window = shown.window, shown.flow.page == wanted {
          var ids: [UnsafeRawPointer?] = [UnsafeRawPointer(bitPattern: UInt(window.windowNumber))]
          if let image = CGImage(
            windowListFromArrayScreenBounds: .null, windowArray: CFArrayCreate(nil, &ids, 1, nil)!,
            imageOption: [.boundsIgnoreFraming])
          {
            row.append(image)
          }
        }
        shown.send(.dismissed)
      }
    }
    gallery.append(row)
  }
  preferences.language = .english
  let chinese = AppPreferences(defaults: pictureDefaults)
  chinese.language = .simplifiedChinese
  check(
    chinese.localized("Draw Area Instead") == "改为手动画框" && gallery.allSatisfy { $0.count == 4 },
    "the guide has its Chinese text and shows every page")
  let picture = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("permission-guide.png")
  let column = gallery.joined().map { $0.width }.max() ?? 1
  let heights = gallery.map { row in row.map { $0.height }.max() ?? 0 }
  if let canvas = CGContext(
    data: nil, width: column * 4 + 50, height: heights.reduce(10) { $0 + $1 + 10 }, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
  {
    canvas.setFillColor(gray: 0.5, alpha: 1)
    canvas.fill(CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height))
    var top = canvas.height - 10
    for (row, height) in zip(gallery, heights) {
      for (i, image) in row.enumerated() {
        canvas.draw(image, in: CGRect(x: 10 + i * (column + 10), y: top - image.height, width: image.width, height: image.height))
      }
      top -= height + 10
    }
    if let image = canvas.makeImage() {
      try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: picture)
    }
  }
  print("look at \(picture.path) as well")
  player.send("front")
  spin(0.4)

  // Full screen
  var uncovered = 0.0
  for (step, seconds) in [("fullscreen", 4.5), ("fullscreen", 3.0)] {
    player.send(step)
    let t = Date()
    var last = Date()
    var state = ""
    while Date().timeIntervalSince(t) < seconds {
      spin(0.01)
      if !covered() { uncovered += Date().timeIntervalSince(last) }
      last = Date()
      let o = order()
      let now =
        "blur \(o.blur.map(String.init) ?? "-") player \(o.player.map(String.init) ?? "-") size \(Int(player.window?.frame.width ?? 0)) visible \(panel.isVisible)"
      if now != state {
        print("       ", String(format: "%.2f", Date().timeIntervalSince(t)), now)
        state = now
      }
    }
    let full = player.window!.frame.width >= screen.width
    check(covered() && full == (seconds > 4), full ? "covers the subtitles in full screen" : "covers them again after leaving full screen")
    if full {
      // Detection is wanted while watching, so the guide must show over a full screen video.
      detect()
      spin(0.4)
      let list = WindowList.onScreen()
      let above = list.firstIndex { $0.id == guide?.windowNumber }
      let below = list.firstIndex { $0.owner == Int(player.process.processIdentifier) && $0.frame.height > 150 }
      check(above != nil && below != nil && above! < below!, "the permission guide shows over a full screen player")
      check(pressGuide("Not Now") && guide == nil, "and goes away again")
    }
  }
  print("       not covered during both transitions: \(Int(uncovered * 1000)) ms")

  // Closing (including player quitting while peeking)
  player.send("close")
  check(wait(2) { !panel.isVisible } != nil, "disappears when the window is closed")
  manager.beginPeek(source: .hotKey)
  player.process.terminate()
  check(wait(3) { manager.blurs.isEmpty && !manager.isPeeking } != nil, "is removed and clears peek when the app quits")

  report = {}
  manager.unregisterHotKeys()
  let capturesSoFar = [capture.looked, capture.asked, capture.opened]
  checkProfiles(defaults: defaults, screenCapture: makePermission())
  checkCorruptProfileSettings(defaults: defaults, preferences: preferences, screenCapture: makePermission())
  check([capture.looked, capture.asked, capture.opened] == capturesSoFar, "remembering blurs per app never touches screen recording")

  checkSubtitleOCR(defaults: defaults, preferences: preferences)
  checkToolbarMotion()

  print(failures == 0 ? "all passed" : "\(failures) failed")
  exit(failures == 0 ? 0 : 1)
}

/// Renders a synthetic 1280×720 video frame with optional hard subtitles, corner logo, and scrolling top danmaku.
/// Strokes are drawn before fill so Vision sees realistic outlined subtitles.
private func renderSubtitleFrame(
  subtitle: String?, danmaku: (text: String, xFraction: Double)? = nil, cornerLogo: String? = "TV-NEWS"
) -> CGImage {
  let width = 1280
  let height = 720
  let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  let bg = NSGradient(
    starting: NSColor(red: 0.14, green: 0.22, blue: 0.34, alpha: 1), ending: NSColor(red: 0.08, green: 0.10, blue: 0.15, alpha: 1))
  bg?.draw(in: NSRect(x: 0, y: 0, width: width, height: height), angle: -90)

  func drawOutlined(_ text: String, fontSize: CGFloat, centerX: CGFloat, centerY: CGFloat, alpha: CGFloat = 1.0) {
    let font = NSFont.boldSystemFont(ofSize: fontSize)
    let strokeAttrs: [NSAttributedString.Key: Any] = [
      .font: font,
      .foregroundColor: NSColor.black.withAlphaComponent(alpha),
      .strokeColor: NSColor.black.withAlphaComponent(alpha),
      .strokeWidth: 6.0,
    ]
    let fillAttrs: [NSAttributedString.Key: Any] = [
      .font: font,
      .foregroundColor: NSColor.white.withAlphaComponent(alpha),
    ]
    let size = (text as NSString).size(withAttributes: fillAttrs)
    let pt = NSPoint(x: centerX - size.width / 2, y: centerY - size.height / 2)
    (text as NSString).draw(at: pt, withAttributes: strokeAttrs)
    (text as NSString).draw(at: pt, withAttributes: fillAttrs)
  }

  if let cornerLogo {
    drawOutlined(cornerLogo, fontSize: 30, centerX: CGFloat(width) * 0.90, centerY: CGFloat(height) * 0.92, alpha: 0.9)
  }
  if let danmaku {
    drawOutlined(danmaku.text, fontSize: 32, centerX: CGFloat(width) * danmaku.xFraction, centerY: CGFloat(height) * 0.85, alpha: 0.95)
  }
  if let subtitle {
    // AppKit origin is bottom-left; y = 12% from bottom places the subtitle near top-left y ≈ 0.85.
    drawOutlined(subtitle, fontSize: 44, centerX: CGFloat(width) * 0.50, centerY: CGFloat(height) * 0.14, alpha: 1.0)
  }
  NSGraphicsContext.restoreGraphicsState()
  return rep.cgImage!
}

/// Renders a synthetic 1280×720 video frame with arbitrary stacked subtitle lines (`centerYFraction` in AppKit bottom-left coordinates).
private func renderMultiLineSubtitleFrame(
  lines: [(text: String, centerYFraction: CGFloat)], danmaku: (text: String, xFraction: Double)? = nil, cornerLogo: String? = "TV-NEWS"
) -> CGImage {
  let width = 1280
  let height = 720
  let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  let bg = NSGradient(
    starting: NSColor(red: 0.14, green: 0.22, blue: 0.34, alpha: 1), ending: NSColor(red: 0.08, green: 0.10, blue: 0.15, alpha: 1))
  bg?.draw(in: NSRect(x: 0, y: 0, width: width, height: height), angle: -90)

  func drawOutlined(_ text: String, fontSize: CGFloat, centerX: CGFloat, centerY: CGFloat, alpha: CGFloat = 1.0) {
    let font = NSFont.boldSystemFont(ofSize: fontSize)
    let strokeAttrs: [NSAttributedString.Key: Any] = [
      .font: font,
      .foregroundColor: NSColor.black.withAlphaComponent(alpha),
      .strokeColor: NSColor.black.withAlphaComponent(alpha),
      .strokeWidth: 6.0,
    ]
    let fillAttrs: [NSAttributedString.Key: Any] = [
      .font: font,
      .foregroundColor: NSColor.white.withAlphaComponent(alpha),
    ]
    let size = (text as NSString).size(withAttributes: fillAttrs)
    let pt = NSPoint(x: centerX - size.width / 2, y: centerY - size.height / 2)
    (text as NSString).draw(at: pt, withAttributes: strokeAttrs)
    (text as NSString).draw(at: pt, withAttributes: fillAttrs)
  }

  if let cornerLogo {
    drawOutlined(cornerLogo, fontSize: 30, centerX: CGFloat(width) * 0.90, centerY: CGFloat(height) * 0.92, alpha: 0.9)
  }
  if let danmaku {
    drawOutlined(danmaku.text, fontSize: 32, centerX: CGFloat(width) * danmaku.xFraction, centerY: CGFloat(height) * 0.85, alpha: 0.95)
  }
  for line in lines {
    drawOutlined(line.text, fontSize: 38, centerX: CGFloat(width) * 0.50, centerY: CGFloat(height) * line.centerYFraction, alpha: 1.0)
  }
  NSGraphicsContext.restoreGraphicsState()
  return rep.cgImage!
}

/// Renders a synthetic 1280×720 video frame with stacked two-line bilingual hard subtitles.
private func renderBilingualSubtitleFrame(
  topLine: String, bottomLine: String, danmaku: (text: String, xFraction: Double)? = nil, cornerLogo: String? = "TV-NEWS"
) -> CGImage {
  // AppKit origin is bottom-left: 19.5% and 11.5% from bottom map to top-left midY ≈ 0.805 and 0.885.
  renderMultiLineSubtitleFrame(
    lines: [(topLine, 0.195), (bottomLine, 0.115)], danmaku: danmaku, cornerLogo: cornerLogo)
}

/// Composites an opaque mask over `area` (normalised top-left coordinates) on `image` so real Vision OCR can verify
/// that the masked language is completely obscured while the preserved language remains readable.
private func maskSubtitleFrame(_ image: CGImage, area: RelativeArea) -> CGImage {
  let width = image.width
  let height = image.height
  let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  let ctx = NSGraphicsContext.current!.cgContext
  ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
  // Convert normalised top-left `area` to AppKit/CG bottom-left pixel coordinates.
  let maskRect = CGRect(
    x: area.x * Double(width),
    y: (1.0 - area.y - area.height) * Double(height),
    width: area.width * Double(width),
    height: area.height * Double(height)
  )
  ctx.setFillColor(NSColor.black.cgColor)
  ctx.fill(maskRect)
  NSGraphicsContext.restoreGraphicsState()
  return rep.cgImage!
}

/// End-to-end check of OCR subtitle detection using real Vision recognition against stand-in player frames.
@MainActor func checkSubtitleOCR(defaults: UserDefaults, preferences: AppPreferences) {
  let screen = NSScreen.screens[0].frame
  let stand = Stand(screen.minX + 120, 140, 800, 450, "ocr-player")
  defer { stand.process.terminate() }
  stand.send("front")
  spin(0.5)
  guard let playerWin = stand.window else {
    check(false, "OCR stand-in player opened")
    return
  }

  let capture = FakeCapture()
  let ocrState = OSAllocatedUnfairLock(
    initialState: (
      frames: [CGImage](), stubBoxes: [[OCRTextBox]]?.none, index: 0, calls: 0, capturedWindowIDs: [Int](),
      diags: [SubtitleOCR.RecognitionDiagnostics]()
    ))
  let ocr = SubtitleOCR(
    frameCount: 5,
    frameInterval: 0.12,
    captureFrame: { windowID in
      ocrState.withLock { state in
        state.calls += 1
        state.capturedWindowIDs.append(windowID)
        guard !state.frames.isEmpty else { return nil }
        let idx = min(state.index, state.frames.count - 1)
        state.index += 1
        return state.frames[idx]
      }
    },
    recognizeFrame: { image in
      if let stub = ocrState.withLock({ state -> [OCRTextBox]? in
        guard let list = state.stubBoxes, !list.isEmpty else { return nil }
        let idx = min(max(0, state.index - 1), list.count - 1)
        return list[idx]
      }) {
        return stub
      }
      let (boxes, diag) = SubtitleOCR.recognizeWithDiagnostics(image)
      let frameNum = ocrState.withLock { state -> Int in
        state.diags.append(diag)
        return state.diags.count
      }
      print(
        String(
          format: "       ocr frame %d: %.0f ms, boxes=%d, plausible=%d, err=%@",
          frameNum, diag.milliseconds, diag.boxCount, diag.plausibleCount, diag.errorDescription ?? "none"))
      return boxes
    }
  )
  let permission = ScreenCapturePermission(preferences: preferences, defaults: defaults, system: capture.system)
  let manager = BlurManager(screenCapture: permission, defaults: defaults, subtitleOCR: ocr)
  defer {
    manager.cancelSubtitleDetection()
    manager.unregisterHotKeys()
  }

  func resetFrames(_ frames: [CGImage], stubBoxes: [[OCRTextBox]]? = nil) {
    ocrState.withLock { $0 = (frames, stubBoxes, 0, 0, [], []) }
  }

  func ocrSummary() -> String {
    let snapshot = ocrState.withLock { ($0.calls, $0.capturedWindowIDs, $0.diags) }
    let times = snapshot.2.map { "\(Int($0.milliseconds))ms(\($0.boxCount)/\($0.plausibleCount))" }.joined(separator: ",")
    return
      "detecting=\(manager.isDetectingSubtitles), blurs=\(manager.blurs.count), status=\(String(describing: manager.statusPanel.currentState)), calls=\(snapshot.0), winIDs=\(snapshot.1), frames=[\(times)]"
  }

  func sendDetectHotKey() {
    guard let id = manager.hotKeyCarbonID(for: .detectSubtitles) else { return }
    var event: EventRef?
    guard
      CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, EventAttributes(kEventAttributeNone), &event) == noErr,
      let event
    else { return }
    var hotKeyID = EventHotKeyID(signature: 0x534D_5354, id: id)
    SetEventParameter(
      event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
      MemoryLayout<EventHotKeyID>.size, &hotKeyID)
    SendEventToEventTarget(event, GetEventDispatcherTarget())
    ReleaseEvent(event)
  }

  let isCI = ProcessInfo.processInfo.environment["CI"] != nil
  let ocrWaitLimit = isCI ? 20.0 : 8.0

  let stubSubtitleFrames: [[OCRTextBox]] = [
    [OCRTextBox(box: RelativeArea(x: 0.30, y: 0.83, width: 0.40, height: 0.055), text: "Line one")],
    [OCRTextBox(box: RelativeArea(x: 0.30, y: 0.83, width: 0.40, height: 0.055), text: "Line two")],
    [OCRTextBox(box: RelativeArea(x: 0.30, y: 0.83, width: 0.40, height: 0.055), text: "Line three")],
    [OCRTextBox(box: RelativeArea(x: 0.30, y: 0.83, width: 0.40, height: 0.055), text: "Line four")],
    [OCRTextBox(box: RelativeArea(x: 0.30, y: 0.83, width: 0.40, height: 0.055), text: "Line five")],
  ]
  manager.add(Rect(x: playerWin.frame.x + 150, y: playerWin.frame.y + 260, width: 500, height: 60))
  guard let resizing = manager.blurs.first else {
    check(false, "resize test blur created")
    return
  }
  let original = resizing.area
  func resize(_ command: String) {
    let before = resizing.currentPlayerFrame.width
    stand.send(command)
    check(wait(2) { resizing.currentPlayerFrame.width != before } != nil, "player resize tracked")
  }
  resize("grow")
  check(near(resizing.visibleArea, original.resolved(in: resizing.currentPlayerFrame)), "default scales proportionally")
  manager.defaultResizeBehavior = .keepSize
  check(
    abs(resizing.visibleArea.width - 500) < 1 && abs(resizing.visibleArea.midX - resizing.currentPlayerFrame.midX) < 1,
    "fixed size immediately restores original width and alignment")
  resize("grow")
  check(abs(resizing.visibleArea.width - 500) < 1 && capture.looked == 0, "fixed size and manual drawing never check capture access")
  manager.defaultResizeBehavior = .redetect
  let deniedChecks = capture.looked
  resize("shrink")
  spin(0.9)
  check(
    near(resizing.visibleArea, original.resolved(in: resizing.currentPlayerFrame)) && capture.looked == deniedChecks && capture.asked == 0
      && permission.window == nil && ocrState.withLock { $0.calls == 0 },
    "denied automatic detection scales without a permission probe or prompt")
  manager.defaultResizeBehavior = .proportional
  capture.allowed = true
  manager.defaultResizeBehavior = .redetect
  let allowedChecks = capture.looked
  resetFrames(Array(repeating: renderSubtitleFrame(subtitle: nil), count: 5), stubBoxes: stubSubtitleFrames)
  resize("shrink")
  spin(0.22)
  resize("shrink")
  spin(0.4)
  check(ocrState.withLock { $0.calls == 0 }, "continuous resize defers capture")
  check(
    wait(4) { resizing.area != original } != nil && capture.looked == allowedChecks + 1 && !manager.statusPanel.isVisible
      && ocrState.withLock { Set($0.capturedWindowIDs) == [playerWin.id] }, "one silent resize scan realigns the same player")
  let aligned = resizing.area
  resetFrames([])
  resize("grow")
  // A slow final capture can otherwise land after resetFrames and count against the cancellation check.
  guard wait(ocrWaitLimit, until: { resizing.resizeTask != nil }) != nil, let scan = resizing.resizeTask else {
    check(false, "empty automatic scan starts", ocrSummary())
    return
  }
  var finished = false
  Task { @MainActor in
    await scan.value
    finished = true
  }
  guard wait(ocrWaitLimit, until: { finished }) != nil else {
    scan.cancel()
    check(false, "empty automatic scan finishes", ocrSummary())
    return
  }
  check(
    ocrState.withLock { $0.calls == ocr.frameCount } && resizing.area == aligned && !manager.statusPanel.isVisible,
    "empty automatic result keeps proportional coverage", ocrSummary())
  resetFrames([])
  resize("grow")
  resizing.isAdjusting = true
  spin(0.8)
  resizing.isAdjusting = false
  resize("shrink")
  resizing.isShown = false
  spin(0.8)
  check(ocrState.withLock { $0.calls == 0 }, "adjusting and hiding cancel pending scans", ocrSummary())
  manager.defaultResizeBehavior = .proportional
  manager.remove(resizing)

  // 1. Without screen recording permission, triggering OCR opens the guide and never invokes OCR capture.
  resetFrames([])
  capture.allowed = false
  sendDetectHotKey()
  spin(0.3)
  check(
    manager.screenCapture.window?.isVisible == true && ocrState.withLock { $0.calls == 0 },
    "detect hotkey requests screen recording guide before running OCR",
    "guide=\(manager.screenCapture.window?.isVisible == true), \(ocrSummary())")
  manager.screenCapture.send(.dismissed)
  spin(0.2)

  // 2. Real Vision OCR across 5 frames with an initial silent frame, English/Japanese/Chinese subtitles, corner logo & scrolling danmaku.
  let dynamicFrames: [CGImage] = [
    renderSubtitleFrame(subtitle: nil, danmaku: ("SCROLLING DANMAKU", 0.72)),
    renderSubtitleFrame(subtitle: "Today we are going to Tokyo", danmaku: ("SCROLLING DANMAKU", 0.56)),
    renderSubtitleFrame(subtitle: "今日は東京へ行きます", danmaku: ("SCROLLING DANMAKU", 0.40)),
    renderSubtitleFrame(subtitle: "今天我们一起去东京玩", danmaku: ("SCROLLING DANMAKU", 0.24)),
    renderSubtitleFrame(subtitle: "Let us enjoy the trip", danmaku: ("SCROLLING DANMAKU", 0.12)),
  ]
  resetFrames(dynamicFrames)
  capture.allowed = true
  stand.send("front")
  spin(0.2)
  sendDetectHotKey()
  check(
    wait(1.0) { manager.isDetectingSubtitles && manager.statusPanel.currentState == .scanning } != nil,
    "OCR shows scanning status pill without stealing focus", ocrSummary())
  check(!manager.statusPanel.panel.isKeyWindow, "scanning status pill does not take keyboard focus")
  let finishedFirst = wait(ocrWaitLimit) { !manager.isDetectingSubtitles }
  check(
    finishedFirst != nil && manager.blurs.count == 1,
    "real Vision OCR locates subtitles and creates blur", ocrSummary())

  guard let blur = manager.blurs.first else {
    check(false, "OCR created a blur for the player", ocrSummary())
    return
  }
  check(
    blur.area.y > 0.70 && blur.area.y + blur.area.height <= 1.0 && blur.area.width >= 0.59,
    "OCR blur covers the bottom subtitle region with padding and excludes top danmaku/logo",
    "area: \(blur.area)")
  check(!blur.isAdjusting, "changing subtitles apply directly without adjust confirmation")
  check(manager.statusPanel.currentState == .found, "aligned confirmation pill appears after locating subtitles")
  check(wait(2.2) { !manager.statusPanel.isVisible } != nil, "aligned confirmation pill dismisses after 1.3 s")

  // 3. Rescanning an existing blur keeps subtitles covered, sweeps the shimmer smoothly, and glides without a 1-frame jump.
  let wrongRect = Rect(x: playerWin.frame.x + 120, y: playerWin.frame.y + 150, width: 420, height: 60)
  manager.add(wrongRect)
  spin(0.2)
  guard let rescanBlur = manager.blurs.first else { return }

  // Verify animateToArea does not jump to destination on frame 0 before starting the spring glide.
  if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
    let startMidY = rescanBlur.visibleArea.midY
    let targetRel = RelativeArea(x: 0.2, y: 0.80, width: 0.6, height: 0.10)
    rescanBlur.animateToArea(targetRel)
    let immediateMidY = rescanBlur.visibleArea.midY
    check(
      abs(immediateMidY - startMidY) < 5,
      "alignment glide does not jump to the destination before animating",
      "start=\(Int(startMidY)), immediate=\(Int(immediateMidY))")
    spin(0.8)
    manager.add(wrongRect)
    spin(0.2)
  }
  guard let rescanTarget = manager.blurs.first else { return }
  resetFrames(dynamicFrames)
  manager.detectSubtitles(for: rescanTarget)
  var uncoveredDuringScan = 0
  var shimmerSamples: [Double] = []
  let scanStart = Date()
  while manager.isDetectingSubtitles && Date().timeIntervalSince(scanStart) < ocrWaitLimit {
    spin(0.02)
    let list = WindowList.onScreen()
    let bIdx = list.firstIndex { $0.id == rescanTarget.panel.windowNumber }
    let pIdx = list.firstIndex { $0.owner == Int(stand.process.processIdentifier) && $0.frame.height > 150 }
    if !(rescanTarget.panel.isVisible && bIdx != nil && pIdx != nil && bIdx! < pIdx!) {
      uncoveredDuringScan += 1
    }
    if let sx = rescanTarget.panel.shimmerPresentationX {
      shimmerSamples.append(sx)
    }
  }
  check(uncoveredDuringScan == 0, "existing blur never uncovers subtitles while scanning", "uncovered: \(uncoveredDuringScan)")
  if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
    let span = (shimmerSamples.max() ?? 0) - (shimmerSamples.min() ?? 0)
    check(
      span > 40, "scanning shimmer advances across the blur bar instead of restarting every tick",
      "span=\(Int(span)), min=\(Int(shimmerSamples.min() ?? 0)), max=\(Int(shimmerSamples.max() ?? 0))")
  }
  check(!rescanTarget.panel.isScanning && rescanTarget.panel.shimmerPresentationX == nil, "scanning shimmer stops after detection")
  check(
    wait(1.5) { rescanTarget.area.y > 0.70 } != nil, "rescan glides existing blur to the detected subtitles",
    "area: \(rescanTarget.area)")
  spin(0.6)

  // 4. Static unchanged text across 5 frames enters adjust mode so the user can confirm or discard it.
  let staticFrame = renderSubtitleFrame(subtitle: "Breaking News Live Broadcast", danmaku: nil)
  resetFrames(Array(repeating: staticFrame, count: 5))
  manager.detectSubtitles(for: rescanTarget)
  check(
    wait(ocrWaitLimit) { !manager.isDetectingSubtitles && rescanTarget.isAdjusting && rescanTarget.adjustPanel?.isVisible == true } != nil,
    "static unchanged text enters adjust mode for confirmation", ocrSummary())
  rescanTarget.isAdjusting = false
  spin(0.3)

  // 5. Frames with only corner logo and scrolling danmaku show not-found prompt and offer manual drawing fallback.
  let emptyFrames: [CGImage] = [
    renderSubtitleFrame(subtitle: nil, danmaku: ("SCROLLING DANMAKU", 0.75)),
    renderSubtitleFrame(subtitle: nil, danmaku: ("SCROLLING DANMAKU", 0.58)),
    renderSubtitleFrame(subtitle: nil, danmaku: ("SCROLLING DANMAKU", 0.41)),
    renderSubtitleFrame(subtitle: nil, danmaku: ("SCROLLING DANMAKU", 0.25)),
    renderSubtitleFrame(subtitle: nil, danmaku: ("SCROLLING DANMAKU", 0.10)),
  ]
  resetFrames(emptyFrames)
  manager.detectSubtitles(for: rescanTarget)
  check(
    wait(ocrWaitLimit) { !manager.isDetectingSubtitles && manager.statusPanel.currentState == .notFound } != nil,
    "shows not-found prompt when only logo and danmaku are present", ocrSummary())
  check(rescanTarget.panel.isVisible && !manager.statusPanel.panel.isKeyWindow, "not-found prompt keeps existing blur and focus")
  check(
    press(preferences.localized("Draw Manually"), in: manager.statusPanel.panel) && !manager.picker.panels.isEmpty,
    "\"Draw Manually\" in not-found prompt launches manual area picker")
  if let sheet = manager.picker.panels.first {
    sheet.cancelOperation(nil)
    sheet.contentView?.cancelOperation(nil)
  }
  check(manager.picker.panels.isEmpty, "manual picker opened from not-found prompt cancels cleanly")

  // 6. Without an existing blur, a status pill over the player hides when another app covers the player.
  //    Uses stubbed empty observations since real Vision OCR was already exercised in steps 2–5.
  for b in manager.blurs { manager.remove(b) }
  spin(0.2)
  let placeholderFrames = Array(repeating: staticFrame, count: 5)
  resetFrames(placeholderFrames, stubBoxes: Array(repeating: [], count: 5))
  stand.send("front")
  spin(0.2)
  manager.detectSubtitles()
  check(
    wait(ocrWaitLimit) { !manager.isDetectingSubtitles && manager.statusPanel.currentState == .notFound } != nil,
    "not-found prompt shows even when no blur exists yet", ocrSummary())
  let chatCover = Stand(screen.minX + 120, 140, 800, 450, "chat")
  defer { chatCover.process.terminate() }
  chatCover.send("front")
  check(
    wait(1.5) { !manager.statusPanel.isVisible } != nil,
    "status pill hides when another app covers the player while no blur exists")
  chatCover.process.terminate()
  spin(0.3)

  // 7. Two windows of the same app: when an existing blur tracks window 1 and window 2 is in front,
  //    detectSubtitles() scans window 2 and replaces the blur on window 2 (behind, minimised, and closed).
  //    Uses stubbed OCR boxes to keep cloud Intel check time well under the job timeout while testing target selection.
  let owner = Int(stand.process.processIdentifier)
  func blurCoversWindow(_ windowID: Int) -> Bool {
    guard let active = manager.blurs.first, active.lastPlayerID == windowID, active.panel.isVisible else { return false }
    let list = WindowList.onScreen()
    guard let bIdx = list.firstIndex(where: { $0.id == active.panel.windowNumber }),
      let pIdx = list.firstIndex(where: { $0.id == windowID })
    else { return false }
    return bIdx < pIdx
  }

  for scenario in ["behind", "minimised", "closed"] {
    for b in manager.blurs { manager.remove(b) }
    if scenario == "closed" { stand.send("restore") }
    stand.send("front")
    // Restoring from minimise animates the window from a smaller intermediate frame; wait until it reaches its full frame.
    let win1Ready = wait(3.0) {
      guard let front = PlayerTracker.frontPlayer(owner: owner, in: WindowList.onScreen()) else { return false }
      return front.id == playerWin.id && near(front.frame, playerWin.frame)
    }
    check(win1Ready != nil, "two-window setup brings window 1 to front (\(scenario))")
    manager.add(Rect(x: playerWin.frame.x + 100, y: playerWin.frame.y + 280, width: 500, height: 60))
    spin(0.2)
    check(manager.blurs.first?.lastPlayerID == playerWin.id, "initial blur tracks window 1 (\(scenario))")

    if scenario == "minimised" {
      stand.send("minimise")
    } else if scenario == "closed" {
      stand.send("close")
    }
    stand.send("sibling")
    guard
      wait(
        2.0,
        until: {
          guard let front = PlayerTracker.frontPlayer(owner: owner, in: WindowList.onScreen()) else { return false }
          return front.id != playerWin.id
        }) != nil,
      let win2 = PlayerTracker.frontPlayer(owner: owner, in: WindowList.onScreen())
    else {
      check(false, "window 2 comes to front (\(scenario))")
      continue
    }
    spin(0.2)
    resetFrames(placeholderFrames, stubBoxes: stubSubtitleFrames)
    manager.detectSubtitles()
    let done = wait(ocrWaitLimit) { !manager.isDetectingSubtitles }
    let capturedIDs = ocrState.withLock { $0.capturedWindowIDs }
    check(
      done != nil && !capturedIDs.isEmpty && capturedIDs.allSatisfy { $0 == win2.id },
      "detectSubtitles scans front window 2 instead of old blurred window 1 (\(scenario))",
      "win1=\(playerWin.id), win2=\(win2.id), captured=\(capturedIDs)")
    check(
      wait(1.0) { blurCoversWindow(win2.id) } != nil,
      "detectSubtitles moves blur to cover front window 2 (\(scenario))",
      "tracked=\(String(describing: manager.blurs.first?.lastPlayerID)), win2=\(win2.id)")
    spin(0.2)
  }

  // 8. Real Vision OCR bilingual subtitle end-to-end checks for BOTH top/bottom orders:
  //    (a) Top English / Bottom Chinese ("上英下中")
  //    (b) Top Chinese / Bottom English ("上中下英")
  //    Verifies masking Chinese hides Chinese while keeping English readable, and masking English hides English
  //    while keeping Chinese readable, plus instant switching from geometry-only cache and language-not-found recovery.
  for b in manager.blurs { manager.remove(b) }
  stand.send("restore")
  stand.send("front")
  _ = wait(3.0) {
    guard let front = PlayerTracker.frontPlayer(owner: owner, in: WindowList.onScreen()) else { return false }
    return front.id == playerWin.id && near(front.frame, playerWin.frame)
  }
  spin(0.2)

  let bilingualPairs: [(en: String, zh: String)] = [
    ("Good morning everyone", "大家早上好"),
    ("Today we visit Tokyo", "今天我们去东京玩"),
    ("Let us grab some coffee", "我们先去买杯咖啡"),
    ("The weather looks great", "今天天气真不错"),
    ("See you at the station", "我们在车站见"),
  ]

  func subtitleLanguagesVisibleInMaskedFrame(_ frame: CGImage, area: RelativeArea) -> [SubtitleLanguage] {
    let masked = maskSubtitleFrame(frame, area: area)
    let boxes = SubtitleOCR.recognize(masked)
    let ratio = Double(masked.width) / Double(masked.height)
    let joined = SubtitleDetector.joined(boxes, aspectRatio: ratio).filter { SubtitleDetector.isPlausible($0) && $0.box.y > 0.65 }
    return joined.map(\.language)
  }

  func verifyBilingualOrder(label: String, chineseOnTop: Bool) {
    let frames: [CGImage] = bilingualPairs.enumerated().map { idx, pair in
      let top = chineseOnTop ? pair.zh : pair.en
      let bottom = chineseOnTop ? pair.en : pair.zh
      return renderBilingualSubtitleFrame(
        topLine: top, bottomLine: bottom, danmaku: ("SCROLLING DANMAKU", 0.72 - Double(idx) * 0.14))
    }
    for b in manager.blurs { manager.remove(b) }
    spin(0.15)
    resetFrames(frames)
    manager.subtitleMaskLanguage = .chinese
    manager.detectSubtitles()
    check(
      wait(ocrWaitLimit) { !manager.isDetectingSubtitles && manager.blurs.count == 1 } != nil,
      "bilingual (\(label)): real Vision OCR creates blur for Chinese Only", ocrSummary())
    guard let bilingualBlur = manager.blurs.first else { return }
    let cnArea = bilingualBlur.area
    let visibleWhenCNMasked = subtitleLanguagesVisibleInMaskedFrame(frames[1], area: cnArea)
    check(
      !visibleWhenCNMasked.contains(.chinese) && visibleWhenCNMasked.contains(.english),
      "bilingual (\(label)): Chinese Only covers Chinese and keeps English clearly readable",
      "area=\(cnArea), visible=\(visibleWhenCNMasked)")

    // Switching language to English Only immediately re-masks from the geometry-only cache with zero extra OCR calls.
    let callsBeforeSwitch = ocrState.withLock { $0.calls }
    manager.subtitleMaskLanguage = .english
    check(
      wait(1.5) { bilingualBlur.area != cnArea } != nil,
      "bilingual (\(label)): switching to English Only moves blur without rescanning",
      "cnArea=\(cnArea), enArea=\(bilingualBlur.area)")
    let callsAfterSwitch = ocrState.withLock { $0.calls }
    check(callsAfterSwitch == callsBeforeSwitch, "bilingual (\(label)): instant language switch runs zero extra OCR captures")
    let enArea = bilingualBlur.area
    if chineseOnTop {
      check(cnArea.y < enArea.y, "bilingual (\(label)): Chinese area sits above English area", "cn=\(cnArea.y), en=\(enArea.y)")
    } else {
      check(enArea.y < cnArea.y, "bilingual (\(label)): English area sits above Chinese area", "en=\(enArea.y), cn=\(cnArea.y)")
    }
    let visibleWhenENMasked = subtitleLanguagesVisibleInMaskedFrame(frames[1], area: enArea)
    check(
      !visibleWhenENMasked.contains(.english) && visibleWhenENMasked.contains(.chinese),
      "bilingual (\(label)): English Only covers English and keeps Chinese clearly readable",
      "area=\(enArea), visible=\(visibleWhenENMasked)")
  }

  verifyBilingualOrder(label: "EN top / ZH bottom", chineseOnTop: false)
  verifyBilingualOrder(label: "ZH top / EN bottom", chineseOnTop: true)

  // 9. Missing target language shows friendly prompt without covering the wrong language, and "Blur All" recovers instantly.
  if let activeBlur = manager.blurs.first {
    let previousArea = activeBlur.area
    manager.subtitleMaskLanguage = .japanese
    spin(0.25)
    check(
      manager.statusPanel.currentState == .languageNotFound(.japanese) && activeBlur.area == previousArea,
      "switching to an absent language reports languageNotFound without moving blur onto wrong language")
    check(
      press(preferences.localized("Blur All"), in: manager.statusPanel.panel),
      "\"Blur All\" button is accessible in languageNotFound status pill")
    check(
      wait(1.5) { manager.subtitleMaskLanguage == .all && activeBlur.area != previousArea } != nil,
      "\"Blur All\" switches mask language to All Languages and covers both bilingual lines",
      "lang=\(manager.subtitleMaskLanguage), area=\(activeBlur.area)")
    let cnTopFrame = renderBilingualSubtitleFrame(topLine: "今天我们去东京玩", bottomLine: "Today we visit Tokyo")
    let visibleWhenAllMasked = subtitleLanguagesVisibleInMaskedFrame(cnTopFrame, area: activeBlur.area)
    check(
      !visibleWhenAllMasked.contains(.chinese) && !visibleWhenAllMasked.contains(.english),
      "All Languages covers both Chinese and English lines", "visible=\(visibleWhenAllMasked)")
  }

  // Fresh scan on English-only frames with Chinese Only selected must NOT create a wrong blur, and "Blur All" creates it from cache.
  for b in manager.blurs { manager.remove(b) }
  spin(0.15)
  let englishOnlyFrames: [CGImage] = [
    renderSubtitleFrame(subtitle: "Good morning everyone"),
    renderSubtitleFrame(subtitle: "Today we visit Tokyo"),
    renderSubtitleFrame(subtitle: "Let us grab some coffee"),
    renderSubtitleFrame(subtitle: "The weather looks great"),
    renderSubtitleFrame(subtitle: "See you at the station"),
  ]
  resetFrames(englishOnlyFrames)
  manager.subtitleMaskLanguage = .chinese
  manager.detectSubtitles()
  check(
    wait(ocrWaitLimit) { !manager.isDetectingSubtitles && manager.statusPanel.currentState == .languageNotFound(.chinese) } != nil,
    "English-only frames with Chinese Only selected show languageNotFound prompt", ocrSummary())
  check(manager.blurs.isEmpty, "absent target language does not silently cover the wrong language")
  let callsBeforeBlurAll = ocrState.withLock { $0.calls }
  check(
    press(preferences.localized("Blur All"), in: manager.statusPanel.panel)
      && wait(1.5) { manager.subtitleMaskLanguage == .all && manager.blurs.count == 1 } != nil,
    "\"Blur All\" from fresh languageNotFound creates blur immediately from cached lines")
  check(ocrState.withLock { $0.calls } == callsBeforeBlurAll, "\"Blur All\" recovery requires zero extra OCR calls")

  // 10. Real Vision OCR regression checks for shifting bilingual line counts (P1 #1) and interleaved 4-line dialogue (P1 #2).
  let shiftingLongFrame1 = renderMultiLineSubtitleFrame(lines: [
    ("今天天气真的很不错", 0.275),
    ("The weather today is wonderful", 0.195),
    ("and perfect for a long walk", 0.115),
  ])
  let shiftingLongFrame2 = renderMultiLineSubtitleFrame(lines: [
    ("我们去公园喝杯咖啡吧", 0.275),
    ("Let us walk over to the park", 0.195),
    ("and grab a hot cup of coffee", 0.115),
  ])
  let shiftingShortFrame = renderMultiLineSubtitleFrame(lines: [
    ("今天天气真的很不错", 0.195),
    ("The weather is great", 0.115),
  ])
  for b in manager.blurs { manager.remove(b) }
  spin(0.15)
  resetFrames([shiftingLongFrame1, shiftingLongFrame2, shiftingShortFrame, shiftingLongFrame1, shiftingShortFrame])
  manager.subtitleMaskLanguage = .chinese
  manager.detectSubtitles()
  check(
    wait(ocrWaitLimit) { !manager.isDetectingSubtitles && manager.blurs.count == 1 } != nil,
    "bilingual (shifting line count): real Vision OCR creates blur for Chinese Only", ocrSummary())
  if let shiftBlur = manager.blurs.first {
    let visLong = subtitleLanguagesVisibleInMaskedFrame(shiftingLongFrame1, area: shiftBlur.area)
    let visShort = subtitleLanguagesVisibleInMaskedFrame(shiftingShortFrame, area: shiftBlur.area)
    check(
      !visLong.contains(.chinese) && visLong.contains(.english) && !visShort.contains(.chinese) && visShort.contains(.english),
      "bilingual (shifting line count): Chinese Only covers Chinese on both long and short frames while leaving English readable",
      "area=\(shiftBlur.area), long=\(visLong), short=\(visShort)")

    // P2 check (a): switching language while blur is hidden updates area silently without popping blur open.
    let beforeHiddenSwitch = shiftBlur.area
    manager.setShown(false, for: shiftBlur)
    spin(0.15)
    manager.subtitleMaskLanguage = .english
    spin(0.15)
    check(
      !shiftBlur.panel.isVisible && shiftBlur.area != beforeHiddenSwitch,
      "switching language while blur is hidden updates area silently without popping blur open")
    manager.setShown(true, for: shiftBlur)
    spin(0.2)
  }

  // Interleaved 4-line dialogue (CN1 / EN1 / CN2 / EN2): sandwiched EN1 must never chop off CN1 or CN2.
  let interleavedFrame1 = renderMultiLineSubtitleFrame(lines: [
    ("第一句说话人中文", 0.355),
    ("First speaker English line", 0.275),
    ("第二句说话人中文", 0.195),
    ("Second speaker English line", 0.115),
  ])
  let interleavedFrame2 = renderMultiLineSubtitleFrame(lines: [
    ("你好欢迎来到这里", 0.355),
    ("Hello and welcome here", 0.275),
    ("很高兴见到你", 0.195),
    ("Nice to meet you today", 0.115),
  ])
  let interleavedFrame3 = renderMultiLineSubtitleFrame(lines: [
    ("我们开始今天的讨论", 0.355),
    ("Let us start our discussion", 0.275),
    ("好的没有问题", 0.195),
    ("Sure no problem at all", 0.115),
  ])
  for b in manager.blurs { manager.remove(b) }
  spin(0.15)
  resetFrames([interleavedFrame1, interleavedFrame2, interleavedFrame3])
  manager.subtitleMaskLanguage = .chinese
  manager.detectSubtitles()
  check(
    wait(ocrWaitLimit) { !manager.isDetectingSubtitles && manager.blurs.count == 1 } != nil,
    "bilingual (interleaved 4-line): real Vision OCR creates blur for Chinese Only", ocrSummary())
  if let interBlur = manager.blurs.first {
    let visInter = subtitleLanguagesVisibleInMaskedFrame(interleavedFrame1, area: interBlur.area)
    check(
      !visInter.contains(.chinese) && visInter.contains(.english),
      "bilingual (interleaved 4-line): Chinese Only covers both Chinese lines without chopping off either",
      "area=\(interBlur.area), visible=\(visInter)")
  }

  // P2 check (b): scanning a second window of the same app replaces window 1 without clearing the new window's language cache.
  let stubBilingualFrames: [[OCRTextBox]] = [
    [
      OCRTextBox(box: RelativeArea(x: 0.30, y: 0.78, width: 0.40, height: 0.048), text: "第一句中文"),
      OCRTextBox(box: RelativeArea(x: 0.28, y: 0.84, width: 0.44, height: 0.044), text: "First English line"),
    ],
    [
      OCRTextBox(box: RelativeArea(x: 0.30, y: 0.78, width: 0.40, height: 0.048), text: "第二句中文"),
      OCRTextBox(box: RelativeArea(x: 0.28, y: 0.84, width: 0.44, height: 0.044), text: "Second English line"),
    ],
    [
      OCRTextBox(box: RelativeArea(x: 0.30, y: 0.78, width: 0.40, height: 0.048), text: "第三句中文"),
      OCRTextBox(box: RelativeArea(x: 0.28, y: 0.84, width: 0.44, height: 0.044), text: "Third English line"),
    ],
  ]
  stand.send("sibling")
  if wait(
    2.0,
    until: {
      guard let front = PlayerTracker.frontPlayer(owner: owner, in: WindowList.onScreen()) else { return false }
      return front.id != playerWin.id
    }) != nil
  {
    spin(0.2)
    resetFrames(Array(repeating: shiftingShortFrame, count: 3), stubBoxes: stubBilingualFrames)
    manager.subtitleMaskLanguage = .chinese
    manager.detectSubtitles()
    check(
      wait(ocrWaitLimit) { !manager.isDetectingSubtitles && manager.blurs.first?.lastPlayerID != playerWin.id } != nil,
      "scanning a sibling window replaces the old blur")
    if let siblingBlur = manager.blurs.first {
      let sibCN = siblingBlur.area
      manager.subtitleMaskLanguage = .english
      check(
        wait(1.5) { siblingBlur.area != sibCN && siblingBlur.area.y > sibCN.y } != nil,
        "switching language immediately after scanning a sibling window still uses the new window's cache",
        "cn=\(sibCN), en=\(siblingBlur.area)")
    }
  }
  manager.subtitleMaskLanguage = .all
}
MainActor.assumeIsolated { runChecks() }
