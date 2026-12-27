// grid <film frame.png> <out.png>: why the glass looked like a plaid in a wide, low bar, and what removes it.
// Glass bends the picture near its edges. In a low bar those edges are everywhere. A larger glass, clipped to the bar, hides them.
import AppKit
import CoreImage
import Shared
let a = CommandLine.arguments, app = NSApplication.shared; app.setActivationPolicy(.accessory); app.finishLaunching()
let film = NSBitmapImageRep(data: try! Data(contentsOf: URL(fileURLWithPath: a[1])))!.cgImage!
let vf = NSScreen.main!.visibleFrame, H = NSScreen.screens[0].frame.height, bar = NSRect(x: 60, y: 60, width: 1100, height: 80)
let w = NSWindow(contentRect: NSRect(x: vf.minX + 40, y: vf.minY + 40, width: 1280, height: 534), styleMask: [.borderless], backing: .buffered, defer: false)
let v = NSView(); v.wantsLayer = true; v.layer!.contents = film; w.contentView = v; w.ignoresMouseEvents = true; w.orderFrontRegardless(); spin(0.4)
func shot(_ ids: [Int], _ f: NSRect) -> CGImage { captureOwn(ids, CGRect(x: f.minX, y: H - f.maxY, width: f.width, height: f.height))! }
let visible = NSRect(x: w.frame.minX + bar.minX, y: w.frame.minY + bar.minY, width: bar.width, height: bar.height)
func clipped(_ inner: NSView, _ m: CGFloat) -> NSView {
  let box = NSView(frame: NSRect(x: 0, y: 0, width: bar.width + 2*m, height: bar.height + 2*m)); box.wantsLayer = true; inner.frame = box.bounds; box.addSubview(inner)
  let k = CALayer(); k.frame = CGRect(x: m, y: m, width: bar.width, height: bar.height); k.backgroundColor = .black; k.cornerRadius = 12; box.layer!.mask = k; return box
}
// Fine stripes: how much brightness wiggles over about 8 points, in 8-bit levels. A real blur of this size has almost none.
func stripes(_ i: CGImage) -> Double {
  let n = i.width, m = i.height, s = 8, r = 2; var px = [UInt8](repeating: 0, count: n*m)
  CGContext(data: &px, width: n, height: m, bitsPerComponent: 8, bytesPerRow: n, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!.draw(i, in: CGRect(x: 0, y: 0, width: n, height: m))
  func at(_ x: Int, _ y: Int) -> Double { var t = 0.0; for dy in -r...r { for dx in -r...r { t += Double(px[(y+dy)*n+x+dx]) } }; return t / 25 }
  var q = 0.0, c = 0.0; for y in stride(from: 24, to: m-24, by: 5) { for x in stride(from: 40, to: n-40, by: 5) { q += pow(at(x-s, y) - 2*at(x, y) + at(x+s, y), 2) + pow(at(x, y-s) - 2*at(x, y) + at(x, y+s), 2); c += 2 } }; return (q/c).squareRoot()
}
let whole = CIImage(cgImage: shot([w.windowNumber], w.frame))
let ideal = CIContext().createCGImage(whole.clampedToExtent().applyingGaussianBlur(sigma: 40), from: CGRect(x: bar.minX*2, y: bar.minY*2, width: bar.width*2, height: bar.height*2))!
var rows: [(String, CGImage)] = [("no blur", shot([w.windowNumber], visible)), ("ideal blur", ideal)]
for (name, m, make) in [("glass, as in M0", 0, { makeView(.glassClear) }), ("glass, larger and clipped", 80, { clipped(makeView(.glassClear), 80) }), ("gaussian 20", 0, { makeView(.gauss20) }), ("gaussian 20, larger and clipped", 50, { clipped(makeView(.gauss20), 50) })] as [(String, CGFloat, () -> NSView)] {
  let p = makePanel(visible.insetBy(dx: -m, dy: -m), .none); p.contentView = make(); p.order(.above, relativeTo: w.windowNumber); spin(0.45); rows.append((name, shot([p.windowNumber, w.windowNumber], visible))); p.orderOut(nil)
}
for (n, i) in rows { print(n.padding(toLength: 32, withPad: " ", startingAt: 0), "fine stripes:", String(format: "%.2f", stripes(i))) }
let rh = 1280 * bar.height / bar.width, rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1280, pixelsHigh: Int((rh + 18) * CGFloat(rows.count)), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep); NSColor.white.setFill(); NSRect(x: 0, y: 0, width: 1280, height: 4000).fill()
for (i, t) in rows.enumerated() { let y = CGFloat(rows.count-1-i)*(rh+18); NSImage(cgImage: t.1, size: .zero).draw(in: NSRect(x: 0, y: y, width: 1280, height: rh)); (t.0 as NSString).draw(at: NSPoint(x: 4, y: y+rh), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 12)]) }
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: a[2]))
