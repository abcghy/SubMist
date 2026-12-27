import Foundation

/// Candidate rules for #14, kept free of platform frameworks so they can move to Core.
/// `score` measures each of them against truth.tsv.
public enum Rules {
  /// Vision often splits one line at a wide space or a full width comma. Puts such pieces back together.
  public static func joined(_ detections: [Detection]) -> [Detection] {
    var lines: [Detection] = []
    for d in detections.sorted(by: { $0.box.x0 < $1.box.x0 }) {
      let b = d.box
      if let i = lines.firstIndex(where: {
        let a = $0.box
        let shared = min(a.y1, b.y1) - max(a.y0, b.y0)
        // The gap is compared with the height in the same unit, so it assumes a picture about 16:9.
        return shared > 0.6 * min(a.height, b.height) && (0.65...1.55).contains(b.height / a.height)
          && (b.x0 - a.x1) * 16 / 9 < 1.2 * max(a.height, b.height)
      }) {
        lines[i] = Detection(
          text: lines[i].text + " " + d.text, box: lines[i].box.union(b), confidence: min(lines[i].confidence, d.confidence))
      } else {
        lines.append(d)
      }
    }
    return lines
  }

  /// Whether a line could be a subtitle at all.
  public static func plausible(_ d: Detection) -> Bool {
    // Smaller is page text or player controls. Two large lines are sometimes read as one box.
    d.box.height >= 0.025 && d.box.height <= 0.2
      // Subtitles reach into the middle fifth, also when left aligned or when the video is not quite centred.
      && d.box.x0 < 0.6 && d.box.x1 > 0.4
      && d.text.filter { !$0.isWhitespace }.count >= 2
  }

  /// Detections at the same height across several frames.
  public struct Row {
    public var items: [(frame: Int, detection: Detection)]
    public var box: Box { items.dropFirst().reduce(items[0].detection.box) { $0.union($1.detection.box) } }
    public var midY: Double { median(items.map { $0.detection.box.midY }) }
    public var height: Double { median(items.map { $0.detection.box.height }) }
    public var frames: Int { Set(items.map(\.frame)).count }
    /// How many different things were written here. OCR jitter does not count.
    public var texts: Int {
      var seen: [String] = []
      for i in items where !seen.contains(where: { similar($0, i.detection.text) }) { seen.append(i.detection.text) }
      return seen.count
    }
  }

  public static func rows(_ frames: [[Detection]]) -> [Row] {
    var rows: [Row] = []
    let items = frames.enumerated().flatMap { f in f.element.map { (frame: f.offset, detection: $0) } }
    for item in items.sorted(by: { $0.detection.box.midY < $1.detection.box.midY }) {
      let b = item.detection.box
      if let i = rows.firstIndex(where: {
        abs($0.midY - b.midY) < 0.5 * max($0.height, b.height) && (0.6...1.7).contains(b.height / $0.height)
      }) {
        rows[i].items.append(item)
      } else {
        rows.append(Row(items: [item]))
      }
    }
    return rows
  }

  /// The same words in every frame of the window: a logo, a watermark, a headline, or a paused video.
  public static func isStatic(_ row: Row, window: Int) -> Bool {
    window >= 3 && row.texts == 1 && row.frames * 5 >= window * 4
  }

  /// The same words further left or right in another frame: bullet comments and tickers.
  public static func isMoving(_ row: Row) -> Bool {
    row.items.contains { a in
      row.items.contains { b in
        a.frame < b.frame && a.detection.text.count >= 3 && similar(a.detection.text, b.detection.text)
          && abs(a.detection.box.midX - b.detection.box.midX) > 0.03
      }
    }
  }

  public struct Options {
    public var plausibleOnly = true
    public var dropMoving = true
    /// Also drops a subtitle that stays for the whole window, and everything while the video is paused.
    public var dropStatic = false
    /// Only accept a place where at least two different things were written.
    public var needChange = false
    public init() {}
  }

  public struct Area {
    public var box: Box
    public var lineHeight: Double
    public init(box: Box, lineHeight: Double) { (self.box, self.lineHeight) = (box, lineHeight) }
  }

  /// Where the subtitles are, from frames taken about a second apart, or nil when nothing looks like them.
  public static func subtitleArea(_ frames: [[Detection]], _ options: Options = Options()) -> Area? {
    let candidates = options.plausibleOnly ? frames.map { joined($0).filter(plausible) } : frames
    var all = rows(candidates)
    if options.dropMoving { all = all.filter { !isMoving($0) } }
    if options.dropStatic { all = all.filter { !isStatic($0, window: frames.count) } }
    // Join rows that touch, so that the two lines of a bilingual or wrapped subtitle stay together.
    var groups: [[Row]] = []
    for row in all.sorted(by: { $0.midY < $1.midY }) {
      if let last = groups.last?.last, row.box.y0 - last.box.y1 < 0.8 * max(row.height, last.height) {
        groups[groups.count - 1].append(row)
      } else {
        groups.append([row])
      }
    }
    // Prefer what shows in many frames, changes often, and sits low.
    func weight(_ group: [Row]) -> Double {
      let items = group.flatMap(\.items)
      let seen = Double(Set(items.map(\.frame)).count)
      let changes = Double(group.map(\.texts).max() ?? 1)
      let low = median(items.map { $0.detection.box.midY }) > 0.55 ? 2.0 : 1.0
      return seen * (1 + 0.5 * min(changes - 1, 3)) * low
    }
    if options.needChange && frames.count >= 3 { groups = groups.filter { $0.contains { $0.texts >= 2 } } }
    guard let best = groups.max(by: { weight($0) < weight($1) }) else { return nil }
    return Area(box: best.dropFirst().reduce(best[0].box) { $0.union($1.box) }, lineHeight: median(best.map(\.height)))
  }

  /// Room for lines longer than the ones seen: the same on both sides of the middle, a quarter wider,
  /// and never narrower than 60% of the picture. A quarter of a line above and below.
  public static func padded(_ area: Area) -> Box {
    let b = area.box
    let half = min(0.48, max(0.3, 1.25 * max(0.5 - b.x0, b.x1 - 0.5)))
    let extra = 0.25 * area.lineHeight
    return Box(0.5 - half, max(0, b.y0 - extra), 0.5 + half, min(1, b.y1 + extra))
  }

  public static func median(_ values: [Double]) -> Double {
    let s = values.sorted()
    return s.isEmpty ? 0 : (s[(s.count - 1) / 2] + s[s.count / 2]) / 2
  }

  /// Whether two readings are the same words, allowing for a misread character or two.
  public static func similar(_ a: String, _ b: String) -> Bool {
    let x = Array(a.lowercased().filter { !$0.isWhitespace }), y = Array(b.lowercased().filter { !$0.isWhitespace })
    let longest = max(x.count, y.count)
    if longest == 0 { return true }
    if abs(x.count - y.count) * 4 > longest { return false }
    var row = Array(0...y.count)
    for i in x.indices {
      var previous = row[0]
      row[0] = i + 1
      for j in y.indices {
        let cost = min(row[j] + 1, row[j + 1] + 1, previous + (x[i] == y[j] ? 0 : 1))
        previous = row[j + 1]
        row[j + 1] = cost
      }
    }
    return row[y.count] * 4 <= longest
  }

  /// Which language a recognised line is written in, for #15.
  public static func language(of text: String) -> String {
    let letters = text.unicodeScalars.filter { $0.properties.isAlphabetic }
    let kana = letters.filter { (0x3040...0x30FF).contains($0.value) }.count
    let han = letters.filter { (0x4E00...0x9FFF).contains($0.value) }.count
    if kana > 0 && (kana + han) * 2 > letters.count { return "ja" }
    return han * 3 > letters.count ? "zh" : "en"
  }
}
