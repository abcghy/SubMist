// sheet <out dir> [clip ...]: 3x4 contact sheets with a percentage grid, used to annotate truth.tsv by eye.
// sheet --overlay <config> <out.png> <clip:frame> ...: those frames with the truth (subtitles yellow,
// distractors red) and what Vision found (green), used to check the annotation and the misses.
import AppKit
import Lib

var args = Array(CommandLine.arguments.dropFirst())

/// Draws `image` into the w x h tile whose top left is (x, top), letterboxed, and returns where it landed.
func draw(_ image: CGImage, _ c: CGContext, x: Int, top: Int, w: Int, h: Int) -> CGRect {
  c.setFillColor(.black)
  c.fill(CGRect(x: x, y: c.height - top - h, width: w, height: h))
  let scale = min(Double(w) / Double(image.width), Double(h) / Double(image.height))
  let fw = Double(image.width) * scale, fh = Double(image.height) * scale
  let r = CGRect(
    x: Double(x) + (Double(w) - fw) / 2, y: Double(c.height - top - h) + (Double(h) - fh) / 2,
    width: fw, height: fh)
  c.draw(image, in: r)
  return r
}

func label(_ text: String, _ at: NSPoint, _ color: NSColor, size: Double) {
  NSAttributedString(
    string: text,
    attributes: [
      .font: NSFont.monospacedSystemFont(ofSize: size, weight: .bold), .foregroundColor: color,
      .backgroundColor: NSColor.black.withAlphaComponent(0.6),
    ]
  ).draw(at: at)
}

func canvas(tiles: Int, columns: Int, w: Int, h: Int, gap: Int) -> CGContext {
  let rows = (tiles + columns - 1) / columns
  let c = context(columns * w + (columns - 1) * gap, rows * h + (rows - 1) * gap)
  c.setFillColor(CGColor(red: 1, green: 0, blue: 1, alpha: 1))
  c.fill(CGRect(x: 0, y: 0, width: c.width, height: c.height))
  NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
  return c
}

if args.first == "--overlay" {
  let config = args[1], out = args[2], picks = args.dropFirst(3)
  let byName = Dictionary(uniqueKeysWithValues: clips().map { ($0.name, $0.frames) })
  let found = results(config), truth = allTruths()
  let (w, h) = (960, 540)
  let c = canvas(tiles: picks.count, columns: 2, w: w, h: h, gap: 6)
  for (i, pick) in picks.enumerated() {
    let p = pick.split(separator: ":")
    let name = String(p[0]), frame = Int(p[1])!
    guard let path = byName[name]?[frame - 1], let image = load(path) else { continue }
    let r = draw(image, c, x: (i % 2) * (w + 6), top: (i / 2) * (h + 6), w: w, h: h)
    func stroke(_ b: Box, _ color: CGColor, _ width: Double) {
      c.setStrokeColor(color)
      c.setLineWidth(width)
      c.stroke(
        CGRect(
          x: r.minX + b.x0 * r.width, y: r.maxY - b.y1 * r.height, width: b.width * r.width,
          height: b.height * r.height))
    }
    for t in truth where t.clip == name && t.applies(to: frame) {
      if t.kind == "sub" {
        stroke(t.box, CGColor(red: 1, green: 1, blue: 0, alpha: 1), 2)
      } else {
        stroke(t.box, CGColor(red: 1, green: 0, blue: 0, alpha: 0.5), 1)
      }
    }
    for d in found.first(where: { $0.clip == name && $0.frame == frame })?.detections ?? [] {
      stroke(d.box, CGColor(red: 0, green: 1, blue: 0, alpha: 1), 1)
    }
    label(" \(pick) ", NSPoint(x: r.minX + 4, y: r.maxY - 20), .yellow, size: 14)
  }
  save(c.makeImage()!, out)
} else {
  let out = args.first ?? samples + "/sheets"
  let wanted = Set(args.dropFirst())
  let (w, h, gap) = (640, 360, 6)
  for clip in clips() where wanted.isEmpty || wanted.contains(clip.name) {
    let c = canvas(tiles: clip.frames.count, columns: 3, w: w, h: h, gap: gap)
    for (i, path) in clip.frames.enumerated() {
      guard let image = load(path) else { continue }
      // The grid is in percent of the frame itself, not of the letterboxed tile.
      let r = draw(image, c, x: (i % 3) * (w + gap), top: (i / 3) * (h + gap), w: w, h: h)
      for p in stride(from: 10, to: 100, by: 10) {
        let gx = r.minX + r.width * Double(p) / 100, gy = r.maxY - r.height * Double(p) / 100
        c.setFillColor(CGColor(red: 0, green: 1, blue: 1, alpha: 0.28))
        c.fill(CGRect(x: gx, y: r.minY, width: 1, height: r.height))
        c.fill(CGRect(x: r.minX, y: gy, width: r.width, height: 1))
        label("\(p)", NSPoint(x: gx - 5, y: r.maxY - 11), .cyan, size: 9)
        label("\(p)", NSPoint(x: r.minX, y: gy - 5), .cyan, size: 9)
      }
      label(" \(i + 1) ", NSPoint(x: r.minX + 16, y: r.maxY - 34), .yellow, size: 18)
    }
    save(c.makeImage()!, "\(out)/\(clip.name).png")
    print(clip.name, "\(c.width)x\(c.height)")
  }
}
