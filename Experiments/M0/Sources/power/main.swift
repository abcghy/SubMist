// power <video> <seconds per run> <rounds>: compares WindowServer CPU and GPU load per blur style over a playing video.
import AVFoundation
import AppKit
import IOKit
import Shared
let a = CommandLine.arguments, secs = Double(a[2])!, rounds = Int(a[3])!, app = NSApplication.shared; app.setActivationPolicy(.accessory); app.finishLaunching()
func gpu() -> Double {
  var it: io_iterator_t = 0; IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it); defer { IOObjectRelease(it) }
  let s = IOIteratorNext(it); defer { IOObjectRelease(s) }
  let d = IORegistryEntryCreateCFProperty(s, "PerformanceStatistics" as CFString, nil, 0)?.takeRetainedValue() as? [String: Any]
  return (d?["Device Utilization %"] as? NSNumber)?.doubleValue ?? .nan
}
func sh(_ s: String) -> String { let p = Process(), o = Pipe(); p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-c", s]; p.standardOutput = o; try! p.run(); let d = o.fileHandleForReading.readDataToEndOfFile(); return String(data: d, encoding: .utf8)!.trimmingCharacters(in: .whitespacesAndNewlines) }
let ws = sh("pgrep -x WindowServer")
func cpu(_ pid: String) -> Double { let t = sh("ps -o time= -p \(pid)").split(separator: ":").compactMap { Double($0) }; return t.reduce(0) { $0*60 + $1 } }
let f = NSScreen.main!.frame, w = NSWindow(contentRect: f, styleMask: [.borderless], backing: .buffered, defer: false)
let item = AVPlayerItem(url: URL(fileURLWithPath: a[1])), player = AVQueuePlayer(), loop = AVPlayerLooper(player: player, templateItem: item); player.isMuted = true
let v = NSView(); v.wantsLayer = true; v.layer = AVPlayerLayer(player: player); w.contentView = v; w.ignoresMouseEvents = true; w.orderFrontRegardless(); player.play(); spin(2)
let styles: [Style] = [.none, .solid, .glassClear, .gauss20]; var r: [Style: [(Double, Double)]] = [:]
for n in 0..<rounds { for s in (n % 2 == 0 ? styles : styles.reversed()) {
  let p = makePanel(NSRect(x: f.width*0.12, y: f.height*0.08, width: f.width*0.76, height: f.height*0.14), s); if s != .none { p.order(.above, relativeTo: w.windowNumber) }; spin(0.8)
  let c0 = cpu(ws), t0 = Date(); var g: [Double] = []; while Date().timeIntervalSince(t0) < secs { spin(0.25); g.append(gpu()) }
  r[s, default: []].append(((cpu(ws) - c0) / Date().timeIntervalSince(t0) * 100, g.reduce(0, +) / Double(g.count))); p.orderOut(nil)
} }
_ = loop; print("video:", a[1].split(separator: "/").last!, "| screen:", f.size, "x", NSScreen.main!.backingScaleFactor)
for s in styles { print(s.rawValue.padding(toLength: 12, withPad: " ", startingAt: 0), "WindowServer CPU %:", r[s]!.map { String(format: "%.1f", $0.0) }, " GPU %:", r[s]!.map { String(format: "%.1f", $0.1) }) }
