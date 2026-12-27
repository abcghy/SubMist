// follow <owner name> <seconds> <style> [chat] [try] [y=0.12] [h=0.15] [standin] [clicks] [level=normal]: keeps a blur panel directly above another app's window and reports how well that works.
import AppKit
import Shared
let a = CommandLine.arguments, owner = a[1], secs = Double(a[2])!, style = Style(rawValue: a[3])!, withChat = a.contains("chat"), tick = a.contains("try") ? 0.05 : 0.008   // measuring needs fast sampling, trying it out does not
func opt(_ k: String, _ d: CGFloat) -> CGFloat { a.first { $0.hasPrefix(k + "=") }.flatMap { Double($0.dropFirst(k.count + 1)) }.map { CGFloat($0) } ?? d }
let bandY = opt("y", 0.12), bandH = opt("h", 0.15)   // fractions of the window height, measured from the bottom
// standin: the target is our own "player" process, so raising it can be scripted. clicks: raise the already active player again and again, like a user clicking in it.
let standin = a.contains("standin"), clicks = a.contains("clicks"), oldBehaviour = a.contains("level=normal")
func launch(_ name: String, _ x: CGFloat, _ y: CGFloat) -> (Process, Pipe) {
  let c = Process(), i = Pipe(), dir = URL(fileURLWithPath: a[0]).deletingLastPathComponent(), exe = dir.appendingPathComponent(name)
  if name != "chat" { try? FileManager.default.removeItem(at: exe); try! FileManager.default.copyItem(at: dir.appendingPathComponent("chat"), to: exe) }
  c.executableURL = exe; c.arguments = ["\(x)", "\(y)"]; c.standardInput = i; try! c.run(); return (c, i)
}
let player = standin ? launch("player", 900, 200) : nil
let app = NSApplication.shared; app.setActivationPolicy(.accessory); app.finishLaunching()
let H = NSScreen.screens[0].frame.height, p = makePanel(NSRect(x: 0, y: 0, width: 100, height: 60), style)
func target(_ l: [Win]) -> Win? { l.filter { $0.owner == owner && $0.layer == 0 && $0.frame.height > 200 }.max { $0.frame.width*$0.frame.height < $1.frame.width*$1.frame.height } }
var lastFrame = CGRect.zero, reorders = 0
func fix(_ l: [Win]) {
  guard let t = target(l) else { p.orderOut(nil); return }
  if t.frame != lastFrame { lastFrame = t.frame; p.setFrame(NSRect(x: t.frame.minX + t.frame.width*0.12, y: H - t.frame.maxY + t.frame.height*bandY, width: t.frame.width*0.76, height: t.frame.height*bandH), display: true) }
  let i = l.firstIndex { $0.id == t.id }!, j = l.firstIndex { $0.id == p.windowNumber }
  // While nothing covers the subtitle area, float above all normal windows: a click that raises the player can then no longer cover the blur.
  let area = CGRect(x: p.frame.minX, y: H - p.frame.maxY, width: p.frame.width, height: p.frame.height)
  let coveredByOthers = l[..<i].contains { $0.layer == 0 && $0.id != p.windowNumber && $0.frame.intersects(area) }
  if !oldBehaviour && !coveredByOthers {
    if p.level != .floating || j == nil { p.level = .floating; p.orderFrontRegardless(); reorders += 1 }
    return
  }
  if p.level != .normal { p.level = .normal; p.order(.above, relativeTo: t.id); reorders += 1; return }
  if j == nil || j! > i || l[(j!+1)..<i].contains(where: { $0.layer == 0 && $0.pid != t.pid }) { p.order(.above, relativeTo: t.id); reorders += 1 }
}
NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { _ in fix(onScreen()) }
if standin { spin(1); player!.1.fileHandleForWriting.write("front\n".data(using: .utf8)!); spin(0.5) }
fix(onScreen()); spin(0.3)
var chat: Process?, pipe = Pipe(), chatPid = -1
if withChat, let t = target(onScreen()) {
  let c = Process(); c.executableURL = URL(fileURLWithPath: a[0]).deletingLastPathComponent().appendingPathComponent("chat")
  c.arguments = ["\(t.frame.midX)", "\(H - t.frame.maxY + 10)"]; c.standardInput = pipe; try! c.run(); chat = c; chatPid = Int(c.processIdentifier); spin(0.8)
}
let t0 = Date(); var step = 0, exposedSince: Date?, exposed: [Double] = [], order: [String] = [], samples = 0, covered = 0, chatClear = 0, chatFront = 0
while Date().timeIntervalSince(t0) < secs {
  spin(tick); let l = onScreen(), now = Date()
  guard let t = target(l) else { continue }
  let i = l.firstIndex { $0.id == t.id }!, j = l.firstIndex { $0.id == p.windowNumber } ?? 9999, c = l.firstIndex { $0.pid == chatPid && $0.layer == 0 }
  samples += 1; if j < i { covered += 1; if let e = exposedSince { exposed.append(now.timeIntervalSince(e)*1000); exposedSince = nil } } else if exposedSince == nil { exposedSince = now }
  if let c, c < i { chatFront += 1; if c < j { chatClear += 1 } }
  let names = [(i, "player"), (j, "BLUR"), (c ?? 9999, "chat")].filter { $0.0 < 9999 }.sorted { $0.0 < $1.0 }.map(\.1).joined(separator: ">")
  if order.last?.hasSuffix(names) != true { order.append(String(format: "%.2fs ", now.timeIntervalSince(t0)) + names) }
  fix(l)
  if withChat, Date().timeIntervalSince(t0) > Double(step + 1) * 1.5 {
    if step % 2 == 1, let player { player.1.fileHandleForWriting.write("front\n".data(using: .utf8)!) } else if step % 2 == 0 { pipe.fileHandleForWriting.write("front\n".data(using: .utf8)!) } else { NSRunningApplication(processIdentifier: pid_t(t.pid))?.activate(options: []) ; let o = Process(); o.executableURL = URL(fileURLWithPath: "/usr/bin/open"); o.arguments = ["-a", owner]; try? o.run() }
    step += 1
  }
  if clicks, Date().timeIntervalSince(t0) > Double(step + 1) * 0.4 { player!.1.fileHandleForWriting.write("front\n".data(using: .utf8)!); step += 1 }
}
player?.0.terminate()
chat?.terminate()
print("owner:", owner, "| frame:", lastFrame, "| samples:", samples, "| blur above player:", samples == 0 ? "n/a" : String(format: "%.1f%%", 100*Double(covered)/Double(samples)), "| reorders:", reorders)
print("exposed periods (ms):", exposed.map { Int($0) }, exposedSince == nil ? "" : "still exposed at end"); if withChat { print("chat in front and not blurred:", "\(chatClear)/\(chatFront)") }
print("order changes:"); order.prefix(16).forEach { print(" ", $0) }
