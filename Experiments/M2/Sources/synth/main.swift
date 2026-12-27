// synth: the controlled set. Draws our own sentences on frames of Blender's open films
// (CC BY, $SUBMIST_SAMPLES/backgrounds, see fetch.sh) in every mix of language, style, place and size,
// and records exactly where each line went. The outline is stroked first and the text filled on top;
// "m0outline" keeps M0's broken order for comparison.
import AppKit
import Lib

let sentences: [(language: String, fonts: [String], lines: [String])] = [
  (
    "zh-Hans", ["PingFangSC-Semibold", "STHeitiSC-Medium"],
    ["我们明天早上八点在车站见面", "你有没有看到我放在桌上的钥匙", "这件事没有你想的那么简单", "别担心，天黑之前一定能赶到",
      "他已经在这里等了整整一个下午", "先把门关上，外面风太大了", "这是我第一次一个人出远门", "如果下雨，比赛就改到下周"]
  ),
  (
    "zh-Hant", ["PingFangTC-Semibold", "STHeitiTC-Medium"],
    ["我們明天早上八點在車站見面", "你有沒有看到我放在桌上的鑰匙", "這件事沒有你想的那麼簡單", "別擔心，天黑之前一定能趕到",
      "他已經在這裡等了整整一個下午", "先把門關上，外面風太大了", "這是我第一次一個人出遠門", "如果下雨，比賽就改到下週"]
  ),
  (
    "en", ["Arial-BoldMT", "HelveticaNeue-Medium"],
    ["We can meet at the station at eight.", "Did you see the keys I left on the table?", "It is not as simple as you think.",
      "Don't worry, we'll get there before dark.", "He has been waiting here all afternoon.", "Close the door, it's windy outside.",
      "This is my first trip on my own.", "If it rains, the match moves to next week."]
  ),
  (
    "ja", ["HiraginoSans-W6", "HiraMaruProN-W4"],
    ["明日の朝八時に駅で会いましょう", "机の上に置いた鍵を見ませんでしたか", "そんなに簡単な話じゃないんだ", "心配しないで、暗くなる前に着くよ",
      "彼は午後ずっとここで待っていた", "風が強いからドアを閉めて", "一人で遠くへ行くのは初めてです", "雨なら試合は来週になります"]
  ),
]
let styles = ["outline", "yellow", "shadow", "box", "plain", "m0outline"]
let places = ["bottom", "middle", "top", "left2"]
let sizes = [0.035, 0.05, 0.07]

let dir = samples + "/backgrounds"
let backgrounds = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
  .filter { $0.hasSuffix(".png") }.sorted().map { load(dir + "/" + $0)! }
guard !backgrounds.isEmpty else { fatalError("no backgrounds in \(dir); run fetch.sh first") }

let (W, H) = (1920.0, 1080.0)
var truth = "", meta = "frame\tlanguage\tstyle\tplace\tsize\tfont\n", frame = 0
try? FileManager.default.removeItem(atPath: samples + "/frames/synth")

for (li, set) in sentences.enumerated() {
  for (si, style) in styles.enumerated() {
    for (pi, place) in places.enumerated() {
      for (zi, size) in sizes.enumerated() {
        frame += 1
        let c = context(Int(W), Int(H))
        // Fill the whole frame with the film picture.
        let back = backgrounds[(frame * 7) % backgrounds.count]
        let s = max(W / Double(back.width), H / Double(back.height))
        let bw = Double(back.width) * s, bh = Double(back.height) * s
        c.draw(back, in: CGRect(x: (W - bw) / 2, y: (H - bh) / 2, width: bw, height: bh))
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)

        let fontName = set.fonts[(si + pi + zi) % set.fonts.count]
        let font = NSFont(name: fontName, size: H * size)!
        var fill: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: style == "yellow" ? NSColor.systemYellow : .white]
        if style == "shadow" {
          let shadow = NSShadow()
          shadow.shadowBlurRadius = 3
          shadow.shadowOffset = NSSize(width: 2, height: -2)
          shadow.shadowColor = .black
          fill[.shadow] = shadow
        }
        if style == "m0outline" {
          fill[.strokeColor] = NSColor.black
          fill[.strokeWidth] = -4
        }
        let count = place == "left2" ? 2 : 1
        let texts = (0..<count).map { set.lines[(frame + li + $0 * 3) % set.lines.count] }
        let lineHeight = font.ascender - font.descender + 4
        let blockHeight = lineHeight * Double(count)
        // Distance from the top of the frame to the top of the block.
        var top = place == "top" ? H * 0.05 : place == "middle" ? H * 0.55 - blockHeight / 2 : H * 0.95 - blockHeight
        for text in texts {
          let string = NSAttributedString(string: text, attributes: fill)
          let width = string.size().width
          let x = place == "left2" ? W * 0.04 : (W - width) / 2
          let origin = NSPoint(x: x, y: H - top - lineHeight)
          if style == "box" {
            NSColor.black.withAlphaComponent(0.55).setFill()
            NSRect(x: x - 14, y: origin.y - 2, width: width + 28, height: lineHeight).fill(using: .sourceOver)
          }
          if style == "outline" || style == "yellow" {
            // A positive width strokes only. The fill drawn afterwards covers the inner half.
            var stroke = fill
            stroke[.strokeColor] = NSColor.black
            stroke[.strokeWidth] = 9
            NSAttributedString(string: text, attributes: stroke).draw(at: origin)
          }
          string.draw(at: origin)
          // The tight box of the glyphs, without the font's side bearings and line spacing.
          let line = CTLineCreateWithAttributedString(string)
          let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
          let baseline = origin.y - font.descender
          let box = Box(
            (x + ink.minX) / W, (H - baseline - ink.maxY) / H, (x + ink.maxX) / W, (H - baseline - ink.minY) / H)
          truth += String(
            format: "synth\t%d\tsub\t%.2f\t%.2f\t%.2f\t%.2f\t%@\n", frame, box.x0 * 100, box.y0 * 100, box.x1 * 100,
            box.y1 * 100, set.language)
          top += lineHeight
        }
        save(c.makeImage()!, String(format: "%@/frames/synth/%03d.png", samples, frame))
        meta += "\(frame)\t\(set.language)\t\(style)\t\(place)\t\(size)\t\(fontName)\n"
      }
    }
  }
}
try! truth.write(toFile: samples + "/synth_truth.tsv", atomically: true, encoding: .utf8)
try! meta.write(toFile: samples + "/synth_meta.tsv", atomically: true, encoding: .utf8)
print(frame, "frames in", samples + "/frames/synth")
