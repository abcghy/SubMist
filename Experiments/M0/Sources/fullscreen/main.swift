// fullscreen <video> <seek seconds> <out dir>: real native full screen, real decoded video, blur panel on top, then capture and OCR.
import AVFoundation
import AppKit
import Shared
let a = CommandLine.arguments, app = NSApplication.shared; app.setActivationPolicy(.regular); app.finishLaunching()
let player = AVPlayer(url: URL(fileURLWithPath: a[1])); player.isMuted = true
let w = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 960, height: 540), styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
w.collectionBehavior = [.fullScreenPrimary]; w.backgroundColor = .black
let v = NSView(); v.wantsLayer = true; let layer = AVPlayerLayer(player: player); v.layer = layer; w.contentView = v
w.makeKeyAndOrderFront(nil); app.activate(ignoringOtherApps: true); spin(0.5); w.toggleFullScreen(nil); spin(2.0)
player.seek(to: CMTime(seconds: Double(a[2])!, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero); spin(0.4); player.rate = 0.08
print("fullscreen:", w.styleMask.contains(.fullScreen), "window:", w.frame)
let R = layer.videoRect, H = NSScreen.main!.frame.height, k = R.width / 1920
let band = NSRect(x: w.frame.minX + R.minX + 240*k, y: w.frame.minY + R.minY + (1080-935)*k, width: 1440*k, height: 150*k)
// The capture below composes the windows in the order we pass, so only the window list proves the real stacking.
if a.contains("trace") {
  let p = makePanel(band, .glassClear); let t0 = Date(); var last = ""
  while Date().timeIntervalSince(t0) < 5 {
    p.order(.above, relativeTo: w.windowNumber); spin(0.05)
    let l = onScreen(), i = l.firstIndex { $0.id == p.windowNumber }, j = l.firstIndex { $0.id == w.windowNumber }
    let now = "panel=\(i.map(String.init) ?? "absent") player=\(j.map(String.init) ?? "absent") playerLayer=\(j.map { String(l[$0].layer) } ?? "-") onActiveSpace=\(p.isOnActiveSpace)"
    if now != last { print(String(format: "%.2fs after seek", Date().timeIntervalSince(t0)), now, "| own windows:", l.filter { $0.pid == Int(getpid()) }.map { "\($0.id)@L\($0.layer) \(Int($0.frame.width))x\(Int($0.frame.height))" }); last = now }
  }
  p.orderOut(nil)
}
for s in Style.allCases {
  let p = makePanel(band, s); p.order(.above, relativeTo: w.windowNumber); spin(0.7)
  let ids = onScreen().map(\.id), above = (ids.firstIndex(of: p.windowNumber) ?? 999) < (ids.firstIndex(of: w.windowNumber) ?? -1)
  let shot = captureOwn([p.windowNumber, w.windowNumber], CGRect(x: w.frame.minX, y: H - w.frame.maxY, width: w.frame.width, height: w.frame.height))
  if let shot { save(shot, "\(a[3])/fs-\(s.rawValue).png"); print(s, "above player:", above, "| OCR:", ocr(shot).map(\.text)) } else { print(s, "above player:", above, "| capture failed") }
  p.orderOut(nil)
}
w.toggleFullScreen(nil); spin(1.5)
