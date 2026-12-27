import AppKit
import Vision

public enum Style: String, CaseIterable { case none, solid, glassClear, glassRegular, gauss12, gauss20, material }

/// Uses the private CABackdropLayer / CAFilter classes. Returns nil when they are missing.
public func gaussian(_ radius: Double) -> NSView? {
  guard let L = NSClassFromString("CABackdropLayer") as? CALayer.Type, let F = NSClassFromString("CAFilter") as? NSObject.Type,
        F.responds(to: NSSelectorFromString("filterWithType:")),
        let f = F.perform(NSSelectorFromString("filterWithType:"), with: "gaussianBlur")?.takeUnretainedValue() as? NSObject else { return nil }
  f.setValue(radius, forKey: "inputRadius"); f.setValue(true, forKey: "inputNormalizeEdges")
  let l = L.init(); l.setValue(true, forKey: "windowServerAware"); l.filters = [f]
  let v = NSView(); v.wantsLayer = true; v.layer = l; return v
}
public func makeView(_ s: Style) -> NSView {
  switch s {
  case .none: return NSView()
  case .solid: let v = NSView(); v.wantsLayer = true; v.layer?.backgroundColor = .black; return v
  case .glassClear, .glassRegular:
    guard #available(macOS 26, *) else { return NSView() }
    let v = NSGlassEffectView(); v.style = s == .glassClear ? .clear : .regular; v.cornerRadius = 12; return v
  case .gauss12: return gaussian(12) ?? NSView()
  case .gauss20: return gaussian(20) ?? NSView()
  case .material: let v = NSVisualEffectView(); v.material = .hudWindow; v.blendingMode = .behindWindow; v.state = .active; return v
  }
}
public func makePanel(_ r: NSRect, _ s: Style, level: NSWindow.Level = .normal) -> NSPanel {
  let p = NSPanel(contentRect: r, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
  p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.ignoresMouseEvents = true; p.hidesOnDeactivate = false
  p.level = level; p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
  p.contentView = makeView(s); return p
}
public struct Win { public let id: Int, pid: Int, owner: String, layer: Int, frame: CGRect }
/// Front to back, current Space only. Needs no permission.
public func onScreen() -> [Win] {
  let l = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
  return l.map { d in
    let b = d[kCGWindowBounds as String] as! [String: CGFloat]
    return Win(id: d[kCGWindowNumber as String] as! Int, pid: d[kCGWindowOwnerPID as String] as! Int, owner: d[kCGWindowOwnerName as String] as? String ?? "?",
               layer: d[kCGWindowLayer as String] as! Int, frame: CGRect(x: b["X"]!, y: b["Y"]!, width: b["Width"]!, height: b["Height"]!)) }
}
/// Captures only the given windows. Meant for windows of this process, which needs no permission.
public func captureOwn(_ ids: [Int], _ r: CGRect) -> CGImage? {
  var p: [UnsafeRawPointer?] = ids.map { UnsafeRawPointer(bitPattern: UInt($0)) }
  return CGImage(windowListFromArrayScreenBounds: r, windowArray: CFArrayCreate(nil, &p, ids.count, nil)!, imageOption: [.bestResolution])
}
public struct Hit { public let text: String, box: CGRect, conf: Float }   // box: pixels, origin top-left
public func ocr(_ i: CGImage, fast: Bool = false) -> [Hit] {
  let q = VNRecognizeTextRequest(); q.recognitionLevel = fast ? .fast : .accurate; q.usesLanguageCorrection = false
  q.recognitionLanguages = fast ? ["en-US"] : ["zh-Hans", "en-US"]
  try? VNImageRequestHandler(cgImage: i).perform([q])
  let w = CGFloat(i.width), h = CGFloat(i.height)
  return (q.results ?? []).compactMap { o in o.topCandidates(1).first.map { Hit(text: $0.string, box: CGRect(x: o.boundingBox.minX*w, y: (1-o.boundingBox.maxY)*h, width: o.boundingBox.width*w, height: o.boundingBox.height*h), conf: $0.confidence) } }
}
public func save(_ i: CGImage, _ path: String) { try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path)) }
public func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

public enum Look: String, CaseIterable { case outline, yellow, shadow, box }
/// Draws lines centred at `y` from the top; returns the pixel rect of each line (top-left origin).
public func draw(_ lines: [String], _ look: Look, size: CGFloat, canvas: CGSize, y: CGFloat, on img: CGImage?) -> (CGImage, [CGRect]) {
  let c = CGContext(data: nil, width: Int(canvas.width), height: Int(canvas.height), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  if let img { c.draw(img, in: CGRect(origin: .zero, size: canvas)) }
  NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
  var a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: .semibold), .foregroundColor: look == .yellow ? NSColor.systemYellow : .white]
  if look == .outline || look == .yellow { a[.strokeColor] = NSColor.black; a[.strokeWidth] = -4 }
  if look == .shadow { let s = NSShadow(); s.shadowBlurRadius = 3; s.shadowOffset = NSSize(width: 1, height: -1); s.shadowColor = .black; a[.shadow] = s }
  var top = y, rects: [CGRect] = []
  for t in lines {
    let s = NSAttributedString(string: t, attributes: a), z = s.size(), o = NSPoint(x: (canvas.width - z.width)/2, y: canvas.height - top - z.height)
    if look == .box { NSColor.black.withAlphaComponent(0.55).setFill(); NSRect(x: o.x-12, y: o.y-2, width: z.width+24, height: z.height+4).fill() }
    s.draw(at: o); rects.append(CGRect(x: o.x, y: top + z.height*0.15, width: z.width, height: z.height*0.7)); top += z.height * 1.05
  }
  NSGraphicsContext.restoreGraphicsState(); return (c.makeImage()!, rects)
}
public struct Cue { public let from: Double, to: Double, text: String }
public func srt(_ path: String) -> [Cue] {
  func t(_ s: String) -> Double { let p = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":").compactMap { Double($0) }; return p.count == 3 ? p[0]*3600+p[1]*60+p[2] : 0 }
  let ls = try! String(contentsOfFile: path, encoding: .utf8).replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n")
  var out: [Cue] = []
  for (i, l) in ls.enumerated() where l.contains("-->") {
    let p = l.components(separatedBy: "-->"); var j = i+1, txt: [String] = []
    while j < ls.count, ls[j].trimmingCharacters(in: .whitespaces).isEmpty { j += 1 }   // some files put a blank line after the time
    while j < ls.count, !ls[j].trimmingCharacters(in: .whitespaces).isEmpty, !ls[j].contains("-->") { txt.append(ls[j].trimmingCharacters(in: .whitespaces)); j += 1 }
    out.append(Cue(from: t(p[0]), to: t(p[1]), text: txt.joined(separator: " ")))
  }
  return out
}
