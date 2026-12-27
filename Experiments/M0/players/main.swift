// Does the app's own code keep real players covered? Safari and QuickTime in full screen, switching Spaces, a second display.
// Takes over the screen and drives the players, so run it on a CI machine (workflow "Real players"), not on a Mac in use.
// Usage: players <folder for screenshots>, with page.html, clip.mov and stand-in "player" next to the program.
import AppKit
import SubMistCore

setbuf(stdout, nil)
let folder = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
let shots = URL(fileURLWithPath: CommandLine.arguments[1])
@MainActor var failures = 0
@MainActor let manager = MainActor.assumeIsolated {
  let defaults = UserDefaults(suiteName: "submist-players")!
  let permission = ScreenCapturePermission(preferences: AppPreferences(defaults: defaults), defaults: defaults)
  return BlurManager(screenCapture: permission, defaults: defaults)
}

@MainActor func check(_ ok: Bool, _ what: String, _ detail: String = "") {
  if !ok { failures += 1 }
  print(ok ? "ok    " : "FAIL  ", what, detail.isEmpty ? "" : "(\(detail))")
}
// Everything waits by running the main loop, because the blur follows its player from there.
@MainActor func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
@MainActor func wait(_ limit: Double, until done: () -> Bool) -> Bool {
  let t = Date()
  while Date().timeIntervalSince(t) < limit {
    if done() { return true }
    spin(0.01)
  }
  return done()
}
@MainActor @discardableResult func shell(_ command: String) -> Int32 {
  let p = Process()
  p.executableURL = URL(fileURLWithPath: "/bin/bash")
  p.arguments = ["-c", command]
  try! p.run()
  _ = wait(30) { !p.isRunning }
  return p.isRunning ? -1 : p.terminationStatus
}
@MainActor func keys(_ keys: String) { shell("osascript -e 'tell application \"System Events\" to \(keys)'") }
@MainActor func shoot(_ name: String) { shell("screencapture -x '\(shots.path)/\(name).png'") }

@MainActor func pid(_ app: String) -> Int? {
  NSWorkspace.shared.runningApplications.first { $0.localizedName == app }.map { Int($0.processIdentifier) }
}
@MainActor func front(_ owner: Int) -> WindowSnapshot? { WindowList.onScreen().first { $0.owner == owner && $0.frame.height > 150 } }
@MainActor func near(_ a: Rect, _ b: Rect) -> Bool {
  abs(a.x - b.x) < 2 && abs(a.y - b.y) < 2 && abs(a.width - b.width) < 3 && abs(a.height - b.height) < 3
}

/// Is the blur over the right part of the player's front window, with nothing but the blur above it?
@MainActor func covered(_ owner: Int) -> Bool {
  let list = WindowList.onScreen()
  guard let blur = manager.blurs.first(where: { $0.owner == owner }), let player = front(owner),
    let above = list.firstIndex(where: { $0.id == blur.panel.windowNumber }), let below = list.firstIndex(where: { $0.id == player.id })
  else { return false }
  let wanted = blur.area.resolved(in: player.frame)
  let margin = (blur.panel.frame.width - wanted.width) / 2
  return above < below && near(Rect(appKit: blur.panel.frame.insetBy(dx: margin, dy: margin)), wanted.roundedOut)
}
/// Watches a change until it settles and says how long the subtitles were uncovered on the way.
@MainActor func watch(_ owner: Int, _ seconds: Double) -> String {
  let t = Date()
  var last = Date()
  var open = 0.0
  while Date().timeIntervalSince(t) < seconds {
    spin(0.01)
    if !covered(owner) { open += Date().timeIntervalSince(last) }
    last = Date()
  }
  let f = front(owner)?.frame
  return "uncovered \(Int(open * 1000)) ms on the way, window \(f.map { "\(Int($0.width))×\(Int($0.height)) at \(Int($0.x)),\(Int($0.y))" } ?? "none")"
}
@MainActor func blurBottom(_ owner: Int) {
  let f = front(owner)!.frame
  manager.add(Rect(x: f.x + f.width * 0.15, y: f.y + f.height * 0.82, width: f.width * 0.7, height: f.height * 0.12))
  spin(0.5)
}
@MainActor func isFull(_ owner: Int, _ screen: NSScreen) -> Bool {
  front(owner).map { $0.frame.width >= screen.frame.width && $0.frame.height >= screen.frame.height - 40 } ?? false
}

/// One WebDriver request.
@MainActor func driver(_ method: String, _ path: String, _ body: [String: Any]? = nil) -> Any? {
  var r = URLRequest(url: URL(string: "http://127.0.0.1:4455\(path)")!)
  r.httpMethod = method
  if let body { r.httpBody = try! JSONSerialization.data(withJSONObject: body) }
  r.setValue("application/json", forHTTPHeaderField: "Content-Type")
  nonisolated(unsafe) var answer: Data?
  nonisolated(unsafe) var finished = false
  URLSession.shared.dataTask(with: r) { data, _, _ in
    answer = data
    finished = true
  }.resume()
  _ = wait(30) { finished }
  let value = answer.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["value"]
  if let error = (value as? [String: Any])?["error"] { print("       driver:", path, error, (value as! [String: Any])["message"] ?? "") }
  return value
}

@MainActor func safari() {
  let server = Process()
  server.executableURL = URL(fileURLWithPath: "/usr/bin/safaridriver")
  server.arguments = ["-p", "4455"]
  try! server.run()
  defer { server.terminate() }
  spin(2)
  guard let session = (driver("POST", "/session", ["capabilities": ["alwaysMatch": ["browserName": "safari"]]]) as? [String: Any])?["sessionId"] else {
    return check(false, "Safari starts")
  }
  let s = "/session/\(session)"
  _ = driver("POST", "\(s)/window/rect", ["x": 300, "y": 120, "width": 1100, "height": 700])
  _ = driver("POST", "\(s)/url", ["url": "http://127.0.0.1:4466/page.html"])
  spin(1)
  guard let owner = pid("Safari"), front(owner) != nil else { return check(false, "Safari has a window") }
  blurBottom(owner)
  check(covered(owner), "Safari: covered in a window")
  shoot("safari-window")
  let button = (driver("POST", "\(s)/element", ["using": "css selector", "value": "#full"]) as? [String: String])?.values.first ?? ""
  var way = ""
  // Entering full screen at different moments, because the blur only looks for new windows every few seconds.
  for round in 1...4 {
    spin(Double(round) * 0.7)
    _ = driver("POST", "\(s)/element/\(button)/click", [:])
    way = watch(owner, 4)
    check(covered(owner) && isFull(owner, NSScreen.screens[0]), "Safari: covered in full screen, round \(round)", way)
    if round == 4 { break }
    _ = driver("POST", "\(s)/execute/sync", ["script": "document.exitFullscreen()", "args": []])
    way = watch(owner, 3)
    check(covered(owner) && !isFull(owner, NSScreen.screens[0]), "Safari: covered after leaving it, round \(round)", way)
  }
  shoot("safari-full")

  // Safari leaves an empty window saying "Click to Exit Full Screen" on the old Space. The blur may cover that, but nothing else.
  let blur0 = manager.blurs[0]
  let blur = blur0.panel
  let full = front(owner)!.id
  keys("key code 123 using control down")
  check(wait(5) { front(owner)?.id != full }, "Safari: another Space can be opened")
  shell("open -a TextEdit; sleep 2")
  keys("keystroke \"n\" using command down")
  spin(1)
  let spot = blur0.area.resolved(in: front(owner)!.frame)
  keys("set position of front window of process \"TextEdit\" to {\(Int(spot.x) + 100), \(Int(spot.y) - 200)}")
  spin(2)
  if let editor = pid("TextEdit"), let other = front(editor) {
    let list = WindowList.onScreen()
    let blurIndex = list.firstIndex { $0.id == blur.windowNumber }
    let above = blurIndex.map { $0 < list.firstIndex { $0.id == other.id }! } ?? false
    check(other.frame.overlaps(spot), "Safari: TextEdit is where the blur would be", "\(other.frame), \(spot)")
    check(!above, "Safari: the blur stays below other apps there", blur.isVisible ? "on Safari's empty window" : "hidden")
  } else {
    check(false, "TextEdit has a window")
  }
  shoot("safari-other-space")
  shell("killall TextEdit")
  spin(12)  // long enough to look at the window list several times
  keys("key code 124 using control down")
  check(wait(5) { covered(owner) }, "Safari: covered again after coming back")

  _ = driver("POST", "\(s)/execute/sync", ["script": "document.exitFullscreen()", "args": []])
  way = watch(owner, 6)
  check(covered(owner) && !isFull(owner, NSScreen.screens[0]), "Safari: covered after leaving full screen", way)
  _ = driver("DELETE", s)
  spin(1)
}

@MainActor func quickTime() {
  shell("open -a 'QuickTime Player' '\(folder.path)/clip.mov'")
  guard wait(20, until: { pid("QuickTime Player").map { front($0) != nil } ?? false }), let owner = pid("QuickTime Player") else {
    return check(false, "QuickTime has a window")
  }
  spin(2)
  blurBottom(owner)
  check(covered(owner), "QuickTime: covered in a window")
  shoot("quicktime-window")
  keys("keystroke \"f\" using {control down, command down}")
  var way = watch(owner, 6)
  check(covered(owner) && isFull(owner, NSScreen.screens[0]), "QuickTime: covered in full screen", way)
  shoot("quicktime-full")
  keys("keystroke \"f\" using {control down, command down}")
  way = watch(owner, 6)
  check(covered(owner) && !isFull(owner, NSScreen.screens[0]), "QuickTime: covered after leaving full screen", way)
  shell("killall 'QuickTime Player'")
  spin(1)
}

/// A second display to the left of and above the main one, so positions on it are negative.
@MainActor func secondDisplay() {
  let d = CGVirtualDisplayDescriptor()
  d.queue = .main
  d.name = "SubMist test"
  (d.maxPixelsWide, d.maxPixelsHigh, d.productID, d.vendorID, d.serialNum) = (1600, 900, 1, 0x5342, 1)
  d.sizeInMillimeters = CGSize(width: 400, height: 225)
  guard let display = CGVirtualDisplay(descriptor: d), let mode = CGVirtualDisplayMode(width: 1600, height: 900, refreshRate: 60) else {
    return check(false, "a second display can be made")
  }
  let settings = CGVirtualDisplaySettings()
  settings.modes = [mode]
  guard display.apply(settings), wait(10, until: { NSScreen.screens.count == 2 }) else { return check(false, "a second display appears") }
  var config: CGDisplayConfigRef?
  CGBeginDisplayConfiguration(&config)
  CGConfigureDisplayOrigin(config, display.displayID, -1600, -500)
  CGCompleteDisplayConfiguration(config, .forSession)
  spin(2)
  let second = NSScreen.screens[1]
  let place = Rect(appKit: second.frame)
  print("       second display \(place)")
  manager.drawArea()
  check(manager.picker.panels.count == 2, "drawing covers both displays")
  manager.picker.panels[0].contentView?.cancelOperation(nil)

  let player = Process()
  let input = Pipe()
  player.executableURL = folder.appendingPathComponent("player")
  player.arguments = ["\(second.frame.minX + 300)", "\(second.frame.minY + 200)", "800", "450", "player"]
  player.standardInput = input
  try! player.run()
  let owner = Int(player.processIdentifier)
  func send(_ s: String) { input.fileHandleForWriting.write((s + "\n").data(using: .utf8)!) }
  guard wait(5, until: { front(owner) != nil }) else { return check(false, "a player opens on the second display") }
  send("second")
  send("front")
  _ = wait(5) { front(owner)!.frame.x < 0 }
  spin(1)
  blurBottom(owner)
  check(front(owner)!.frame.x < 0 && covered(owner), "second display: covered in a window", watch(owner, 0.2))
  send("fullscreen")
  var way = watch(owner, 5)
  check(covered(owner) && isFull(owner, second), "second display: covered in full screen", way)
  shoot("second-display-full")
  send("fullscreen")
  way = watch(owner, 4)
  check(covered(owner) && !isFull(owner, second), "second display: covered after leaving full screen", way)
  send("main")
  way = watch(owner, 1.5)
  check(covered(owner) && front(owner)!.frame.x >= 0, "covered after moving to the main display", way)
  player.terminate()
  spin(0.5)
  withExtendedLifetime(display) {}
}

MainActor.assumeIsolated {
  let app = NSApplication.shared
  app.setActivationPolicy(.accessory)
  app.finishLaunching()
  safari()
  quickTime()
  secondDisplay()
  print(failures == 0 ? "all passed" : "\(failures) failed")
  exit(failures == 0 ? 0 : 1)
}
