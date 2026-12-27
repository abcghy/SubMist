// Can the text still be read under each style? White text on black is the hardest case. Usage: legibility <out.png> [film frame]
// Captures only this process's own windows, which needs no permission. Look at the picture too: people read better than OCR.
import AppKit
import SubMistCore
import Vision

@MainActor func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

final class Scene: NSView {
  var size = 40.0, film: NSImage?
  static let text = ["我从来没有见过这样的东西", "Why don't you just admit it?"]
  static func font(_ size: Double) -> NSFont { NSFont(name: "PingFangSC-Semibold", size: size) ?? .boldSystemFont(ofSize: size) }
  override func draw(_ dirtyRect: NSRect) {
    NSColor.black.setFill()
    bounds.fill()
    film?.draw(in: bounds)
    for (i, t) in Self.text.enumerated() {
      let line = NSAttributedString(string: t, attributes: [.font: Self.font(size), .foregroundColor: NSColor.white])
      let z = line.size()
      let at = NSPoint(x: bounds.width * (i == 0 ? 0.27 : 0.75) - z.width / 2, y: bounds.midY - z.height / 2)
      // Outline first, letters on top. The other way round eats into the letters.
      NSAttributedString(string: t, attributes: [.font: Self.font(size), .strokeColor: NSColor.black, .strokeWidth: 10]).draw(at: at)
      line.draw(at: at)
    }
  }
}
func read(_ image: CGImage) -> String {
  let request = VNRecognizeTextRequest()
  request.recognitionLanguages = ["zh-Hans", "en-US"]
  try? VNImageRequestHandler(cgImage: image).perform([request])
  return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " / ")
}
@MainActor func run() {
  let app = NSApplication.shared
  app.setActivationPolicy(.accessory)
  app.finishLaunching()
  let args = CommandLine.arguments
  let visible = NSScreen.main!.visibleFrame
  let width = min(1500, visible.width - 40)
  let sizes = [24.0, 36, 48, 64]
  let window = NSPanel(
    contentRect: NSRect(x: visible.minX + 20, y: visible.minY + 120, width: width, height: 240),
    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
  let scene = Scene()
  scene.film = args.count > 2 ? NSImage(contentsOfFile: args[2]) : nil
  window.contentView = scene
  window.ignoresMouseEvents = true
  window.orderFrontRegardless()
  var variants: [(String, BlurStyle, BlurStrength)?] = [nil, ("glass", .glass, .medium)]
  variants += BlurStrength.allCases.map { ("gaussian \($0)", .gaussian, $0) }
  var rows: [(String, CGImage)] = []
  var readable = 0
  for variant in variants {
    for size in sizes {
      scene.size = size
      scene.needsDisplay = true
      let height = (size * 1.6).rounded()
      let f = window.frame
      let area = Rect(appKit: NSRect(x: f.minX + 10, y: f.midY - height / 2, width: f.width - 20, height: height))
      let panel = BlurPanel()
      var ids = [window.windowNumber]
      if let variant {
        panel.cover(area, style: variant.1, strength: variant.2)
        panel.level = .floating
        panel.orderFrontRegardless()
        ids.insert(panel.windowNumber, at: 0)
      }
      spin(0.3)
      var p: [UnsafeRawPointer?] = ids.map { UnsafeRawPointer(bitPattern: UInt($0)) }
      let image = CGImage(
        windowListFromArrayScreenBounds: CGRect(x: area.x, y: area.y, width: area.width, height: area.height),
        windowArray: CFArrayCreate(nil, &p, ids.count, nil)!, imageOption: [.bestResolution])!
      panel.orderOut(nil)
      let text = read(image)
      let name = "\(variant?.0 ?? "no blur"), \(Int(size)) pt"
      if variant != nil, !text.isEmpty { readable += 1 }
      print(name.padding(toLength: 26, withPad: " ", startingAt: 0), text.isEmpty ? "-" : "READS: \(text)")
      rows.append((name, image))
    }
  }

  // Verify peeking reveals subtitles on real pixels and closing restores unreadable blur (including Gaussian radius).
  func waitUntil(_ limit: Double, _ done: () -> Bool) {
    let deadline = Date().addingTimeInterval(limit)
    while Date() < deadline && !done() { spin(0.01) }
  }
  scene.size = 40
  scene.needsDisplay = true
  let peekHeight = (40.0 * 1.6).rounded()
  let wf = window.frame
  let peekArea = Rect(appKit: NSRect(x: wf.minX + 10, y: wf.midY - peekHeight / 2, width: wf.width - 20, height: peekHeight))
  for (label, style, strength) in [
    ("glass", BlurStyle.glass, BlurStrength.medium), ("gaussian medium", .gaussian, .medium), ("solid", .solid, .medium),
  ] {
    let panel = BlurPanel()
    panel.cover(peekArea, style: style, strength: strength)
    panel.level = .floating
    panel.orderFrontRegardless()
    var p: [UnsafeRawPointer?] = [panel.windowNumber, window.windowNumber].map { UnsafeRawPointer(bitPattern: UInt($0)) }
    let list = CFArrayCreate(nil, &p, 2, nil)!
    func capture() -> CGImage {
      CGImage(
        windowListFromArrayScreenBounds: CGRect(x: peekArea.x, y: peekArea.y, width: peekArea.width, height: peekArea.height),
        windowArray: list, imageOption: [.bestResolution])!
    }
    spin(0.3)
    let before = read(capture())
    panel.setPeeking(true)
    waitUntil(1.2) { panel.peekVisibility == 0 }
    spin(0.1)
    let during = read(capture())
    panel.setPeeking(false)
    waitUntil(1.5) { panel.peekVisibility == 1 }
    spin(0.1)
    let afterImage = capture()
    let after = read(afterImage)
    panel.orderOut(nil)
    if !before.isEmpty || during.isEmpty || !after.isEmpty { readable += 1 }
    let name = "\(label) after peek, 40 pt"
    print(
      name.padding(toLength: 26, withPad: " ", startingAt: 0),
      "before:\(before.isEmpty ? "-" : "READS") during:\(during.isEmpty ? "UNREADABLE" : "ok") after:\(after.isEmpty ? "-" : "READS: \(after)")"
    )
    if style != .solid { rows.append((name, afterImage)) }
  }
  let scale = 1200 / width
  let heights: [Double] = rows.map { Double($0.1.height) / 2 * scale }
  let total: Double = heights.reduce(0, +) + 16 * Double(rows.count)
  let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: 1200, pixelsHigh: Int(total),
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  NSColor.white.setFill()
  NSRect(x: 0, y: 0, width: 1200, height: rep.pixelsHigh).fill()
  var y = Double(rep.pixelsHigh)
  for ((name, image), h) in zip(rows, heights) {
    y -= 16
    (name as NSString).draw(at: NSPoint(x: 4, y: y), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 11)])
    y -= h
    NSImage(cgImage: image, size: .zero).draw(in: NSRect(x: 0, y: y, width: 1200, height: h))
  }
  try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[1]))
  print(readable == 0 ? "nothing readable by OCR" : "\(readable) still readable")
  exit(readable == 0 ? 0 : 1)
}
MainActor.assumeIsolated { run() }
