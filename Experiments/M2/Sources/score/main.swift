// score [--detail config] [config ...]: runs Vision over every frame and prints the tables for README.md.
// All configurations take about 25 minutes.
// score --misses config: every subtitle line that was not located, to check by eye with `sheet --overlay`.
// score --picks config frames [static] [change]: per video, what the area the rules choose contains.
// The recognised text belongs to other people's videos and pages: never write or print it.
import Foundation
import Lib

let truth = allTruths()
let byClip = Dictionary(grouping: truth, by: \.clip)
let args = Array(CommandLine.arguments.dropFirst())
let detail = args.first == "--detail" ? args[1] : "auto"
let only = args.dropFirst(args.first == "--detail" ? 2 : 0)

/// Each configuration runs at most once per invocation.
var cache: [String: [FrameResult]] = [:]
func results(_ name: String) -> [FrameResult] {
  if let done = cache[name] { return done }
  let found = recognizeAll(configuration(named: name))
  cache[name] = found
  return found
}

func lines(_ clip: String, _ frame: Int) -> [Truth] {
  (byClip[clip] ?? []).filter { $0.kind == "sub" && $0.applies(to: frame) }
}
func source(_ clip: String) -> String { clip == "synth" ? "synth" : clip.hasPrefix("web_") ? "web" : "clip" }
func percent(_ a: Int, _ b: Int) -> String { b == 0 ? "–" : String(format: "%.1f%%", 100 * Double(a) / Double(b)) }
func ratio(_ a: Int, _ b: Int) -> String { "\(a)/\(b) (\(percent(a, b)))" }
func f(_ v: Double, _ digits: Int = 1) -> String { String(format: "%.\(digits)f", v) }
func quantile(_ v: [Double], _ q: Double) -> Double {
  let s = v.sorted()
  return s.isEmpty ? 0 : s[min(s.count - 1, Int(q * Double(s.count)))]
}
func table(_ header: [String], _ rows: [[String]]) {
  print("| " + header.joined(separator: " | ") + " |")
  print("|" + header.map { _ in "---" }.joined(separator: "|") + "|")
  for r in rows { print("| " + r.joined(separator: " | ") + " |") }
  print()
}

/// One annotated subtitle line and what one configuration made of it.
struct Line {
  var clip: String
  var frame: Int
  var truth: Truth
  var match: Match
  var text: String
}

func scored(_ found: [FrameResult]) -> [Line] {
  found.flatMap { r in
    lines(r.clip, r.frame).map { t in
      let m = match(t.box, r.detections)
      let text = r.detections.filter { d in m.union.map { $0.overlap(d.box) > 0.5 * d.box.area } ?? false }
        .sorted { $0.box.x0 < $1.box.x0 }.map(\.text).joined(separator: " ")
      return Line(clip: r.clip, frame: r.frame, truth: t, match: m, text: text)
    }
  }
}
func located(_ l: [Line]) -> String { ratio(l.filter { $0.match.located }.count, l.count) }

if args.first == "--picks" {
  let n = Int(args[2])!
  var options = Rules.Options()
  options.needChange = args.contains("change")
  options.dropStatic = args.contains("static")
  for (clip, frames) in Dictionary(grouping: results(args[1]).filter { source($0.clip) != "synth" }, by: \.clip).sorted(by: { $0.key < $1.key }) {
    let ordered = frames.sorted { $0.frame < $1.frame }
    let has = (byClip[clip] ?? []).contains { $0.kind == "sub" }
    var picks: [String: Int] = [:]
    for start in 0...(ordered.count - n) {
      let window = Array(ordered[start..<start + n])
      guard let a = Rules.subtitleArea(window.map(\.detections), options) else {
        picks["nothing", default: 0] += 1
        continue
      }
      var kinds: [String: Int] = [:]
      for r in window {
        let here = (byClip[clip] ?? []).filter { $0.applies(to: r.frame) }
        for d in Rules.joined(r.detections).filter(Rules.plausible) where d.box.overlap(a.box) > 0.5 * d.box.area {
          kinds[kind(of: d.box, here), default: 0] += 1
        }
      }
      picks[kinds.max { $0.value < $1.value }?.key ?? "?", default: 0] += 1
    }
    print(has ? "subs  " : "NONE  ", clip, picks.sorted { $0.value > $1.value }.map { "\($0.key):\($0.value)" }.joined(separator: " "))
  }
  exit(0)
}

if args.first == "--misses" {
  for l in scored(results(args[1])) where !l.match.located {
    let m = l.match, b = l.truth.box
    print(
      "\(l.clip):\(l.frame)", l.truth.language,
      "y=\(f(b.midY * 100, 0)) x=\(f(b.x0 * 100, 0))-\(f(b.x1 * 100, 0)) across=\(f(m.across, 2)) down=\(f(m.down, 2))",
      m.union.map { "found x=\(f($0.x0 * 100))-\(f($0.x1 * 100)) y=\(f($0.y0 * 100))-\(f($0.y1 * 100))" } ?? "")
  }
  exit(0)
}

// MARK: every configuration

let configs = OCRConfig.all.map(\.name).filter { only.isEmpty || only.contains($0) || $0 == detail }
print("### 各配置\n")
table(
  ["配置", "下载的视频帧", "网页截图", "合成帧", "单帧中位耗时 ms", "95 分位 ms", "整页网页中位 ms"],
  configs.map { name in
    let found = results(name), all = scored(found)
    let ms = found.filter { source($0.clip) == "clip" && $0.width == 1920 }.map(\.milliseconds)
    let pages = found.filter { $0.clip.hasSuffix("_page") }.map(\.milliseconds)
    return [name] + ["clip", "web", "synth"].map { s in located(all.filter { source($0.clip) == s }) }
      + [f(quantile(ms, 0.5), 0), f(quantile(ms, 0.95), 0), f(quantile(pages, 0.5), 0)]
  })

// MARK: one configuration in detail

let found = results(detail)
let all = scored(found)
let real = all.filter { source($0.clip) != "synth" }
print("### 真实画面，按类别（\(detail)）\n")
func breakdown(_ title: String, _ key: (Line) -> String, _ items: [Line]) {
  table(
    [title, "定位到"],
    Dictionary(grouping: items, by: key).sorted { $0.key < $1.key }.map { [$0.key, located($0.value)] })
}
breakdown("语言", { $0.truth.language }, real)
breakdown("位置", { $0.truth.box.midY < 0.33 ? "上 1/3" : $0.truth.box.midY < 0.7 ? "中间" : "下 30%" }, real)
breakdown("字高（占画面）", { $0.truth.box.height < 0.04 ? "< 4%" : $0.truth.box.height < 0.07 ? "4%–7%" : "≥ 7%" }, real)
let perFrame = Dictionary(grouping: real, by: { "\($0.clip):\($0.frame)" })
breakdown("每帧行数", { "\(perFrame["\($0.clip):\($0.frame)"]!.count)" }, real)
breakdown("视频", { $0.clip }, real)

// MARK: synthetic set

var meta: [Int: [String]] = [:]
for row in ((try? String(contentsOfFile: samples + "/synth_meta.tsv", encoding: .utf8)) ?? "").split(separator: "\n").dropFirst() {
  let c = row.split(separator: "\t").map(String.init)
  meta[Int(c[0])!] = c
}
let compared = ["auto", "ja", "cjk", "auto@640"].filter { configs.contains($0) }
let synthetic = compared.map { scored(results($0).filter { $0.clip == "synth" }) }
print("### 合成帧\n")
for (title, column) in [("语言", 1), ("样式", 2), ("位置", 3), ("字高（占画面）", 4)] {
  let keys = Set(meta.values.map { $0[column] }).sorted()
  table(
    [title] + compared,
    keys.map { key in [key] + synthetic.map { located($0.filter { meta[$0.frame]?[column] == key }) } })
}

// MARK: how tight the boxes are (exact truth, so synthetic only)

var padX: [Double] = [], padY: [Double] = [], ious: [Double] = [], grow: [Double] = []
for l in all where source(l.clip) == "synth" && l.match.located {
  let u = l.match.union!, t = l.truth.box
  padX += [t.x0 - u.x0, u.x1 - t.x1].map { $0 * 100 }
  padY += [(t.y0 - u.y0) / t.height, (u.y1 - t.y1) / t.height]
  grow.append(u.height / t.height)
  ious.append(u.iou(t))
}
print("### 框的松紧（合成帧，\(detail)，已定位的行）\n")
table(
  ["量", "5 分位", "中位", "95 分位"],
  [
    ["左右每侧比字形多出（占画面宽 %）"] + [0.05, 0.5, 0.95].map { f(quantile(padX, $0), 2) },
    ["上下每侧比字形多出（占字高）"] + [0.05, 0.5, 0.95].map { f(quantile(padY, $0), 2) },
    ["框高 ÷ 字形高"] + [0.05, 0.5, 0.95].map { f(quantile(grow, $0), 2) },
    ["与字形框的 IoU"] + [0.05, 0.5, 0.95].map { f(quantile(ious, $0), 2) },
  ])

// MARK: language of each line, for #15

print("### 按文字判断语言（双语视频里已定位的行）\n")
let bilingual = Set(real.map(\.clip)).filter { c in Set(real.filter { $0.clip == c }.map(\.truth.language)).count > 1 }
table(
  ["配置", "判对", "判错的是什么"],
  configs.filter { !["rects", "fast"].contains($0) }.map { name in
    let l = scored(results(name)).filter { bilingual.contains($0.clip) && $0.match.located }
    let wrong = l.filter { Rules.language(of: $0.text) != String($0.truth.language.prefix(2)) }
    let kinds = Dictionary(grouping: wrong, by: { "\($0.truth.language.prefix(2))→\(Rules.language(of: $0.text))" })
      .sorted { $0.key < $1.key }.map { "\($0.key) \($0.value.count)" }.joined(separator: "，")
    return [name, ratio(l.count - wrong.count, l.count), kinds]
  })

// MARK: distractors

struct Seen {
  var clip: String
  var frame: Int
  var kind: String
  var d: Detection
  var static_ = false
  var moving = false
}
var seen: [Seen] = []
let real_ = found.filter { source($0.clip) != "synth" }
for (clip, frames) in Dictionary(grouping: real_, by: \.clip) {
  let ordered = frames.sorted { $0.frame < $1.frame }
  for (i, r) in ordered.enumerated() {
    let here = (byClip[clip] ?? []).filter { $0.applies(to: r.frame) }
    for d in r.detections {
      var s = Seen(clip: clip, frame: r.frame, kind: kind(of: d.box, here), d: d)
      // Static: the same words in the same place in at least 80% of the clip's frames.
      let repeats = ordered.filter { o in
        o.detections.contains { $0.box.iou(d.box) > 0.5 && Rules.similar($0.text, d.text) }
      }.count
      s.static_ = repeats * 5 >= ordered.count * 4
      // Moving: the same words at the same height, further left or right in the next frame.
      if i + 1 < ordered.count {
        s.moving = ordered[i + 1].detections.contains {
          abs($0.box.midY - d.box.midY) < d.box.height / 2 && Rules.similar($0.text, d.text)
            && abs($0.box.midX - d.box.midX) > 0.02 && d.text.count >= 3
        }
      }
      seen.append(s)
    }
  }
}
let frameCount = real_.count
print("### 识别到的每一块文字是什么（真实画面 \(frameCount) 帧，\(detail)）\n")
func describe(_ kind: String, _ s: [Seen]) -> [String] {
  let frames = Set(s.map { "\($0.clip):\($0.frame)" }).count
  func middle(_ value: (Seen) -> Double) -> Double { quantile(s.map(value), 0.5) }
  var row = [kind, "\(s.count)", percent(frames, frameCount)]
  row.append(f(middle { $0.d.box.height * 100 }))
  row.append(f(middle { $0.d.box.width * 100 }))
  row.append(f(middle { $0.d.box.midY * 100 }, 0))
  row.append(f(middle { abs($0.d.box.midX - 0.5) * 100 }, 0))
  row.append(f(middle { $0.d.confidence }, 2))
  row.append(percent(s.filter(\.static_).count, s.count))
  row.append(percent(s.filter(\.moving).count, s.count))
  row.append(percent(s.filter { Rules.plausible($0.d) }.count, s.count))
  return row
}
table(
  ["类别", "识别框数", "出现的帧", "字高中位 %", "宽中位 %", "中心高度中位 %", "离中线中位 %", "置信度中位", "静止不变", "水平移动", "过单帧规则"],
  Dictionary(grouping: seen, by: \.kind).sorted { $0.value.count > $1.value.count }.map { describe($0.key, $0.value) })

var lineCount = 0, lineSubs = 0, keptCount = 0, keptSubs = 0, linesLost = 0, linesTotal = 0
for r in real_ {
  let here = (byClip[r.clip] ?? []).filter { $0.applies(to: r.frame) }
  let whole = Rules.joined(r.detections), keptLines = whole.filter(Rules.plausible)
  lineCount += whole.count
  lineSubs += whole.filter { kind(of: $0.box, here) == "sub" }.count
  keptCount += keptLines.count
  keptSubs += keptLines.filter { kind(of: $0.box, here) == "sub" }.count
  for t in here where t.kind == "sub" && match(t.box, r.detections).located {
    linesTotal += 1
    linesLost += match(t.box, keptLines).located ? 0 : 1
  }
}
table(
  ["只看单帧（同一行的碎片先拼起来）", "文字块里是字幕的", "找到的字幕行里被规则丢掉的"],
  [
    ["不过滤", ratio(lineSubs, lineCount), "0"],
    ["单帧规则", ratio(keptSubs, keptCount), ratio(linesLost, linesTotal)],
  ])

// MARK: the whole pipeline on a window of frames

let harmful: Set<String> = ["logo", "watermark", "title", "ticker", "danmaku", "ui", "page"]
let clipResults = Dictionary(grouping: real_, by: \.clip).mapValues { $0.sorted { $0.frame < $1.frame } }
let withSubs = clipResults.keys.filter { c in (byClip[c] ?? []).contains { $0.kind == "sub" } }.sorted()
let without = clipResults.keys.filter { !withSubs.contains($0) }.sorted()

func naive(_ frames: [[Detection]]) -> Rules.Area? {
  let b = frames.flatMap { $0.map(\.box) }
  return b.first.map { first in
    Rules.Area(box: b.reduce(first) { $0.union($1) }, lineHeight: Rules.median(b.map(\.height)))
  }
}
func options(_ change: (inout Rules.Options) -> Void) -> ([[Detection]]) -> Rules.Area? {
  var o = Rules.Options()
  change(&o)
  return { Rules.subtitleArea($0, o) }
}
let strategies: [(String, ([[Detection]]) -> Rules.Area?)] = [
  ("A 全部框取并集", naive),
  ("B 单帧规则 + 挑一组", options { $0.dropMoving = false }),
  ("C = B + 去掉移动的行", options { _ in }),
  ("D = C + 去掉静止的行", options { $0.dropStatic = true }),
  ("E = C + 要求文字换过", options { $0.needChange = true }),
]

print("### 整套流程：从几帧（间隔 1 秒）算出遮挡区域\n")
print("有字幕的视频 \(withSubs.count) 段，没有字幕的 \(without.count) 段：\(without.joined(separator: "、"))\n")
var rows: [[String]] = []
for n in [1, 3, 5, 8] {
  for (name, area) in strategies where n >= 3 || name.hasPrefix("A") || name.hasPrefix("B") {
    var windows = 0, hit = 0, blank = 0, blankHit = 0, covered = 0, coverable = 0, harmed = 0, heights: [Double] = []
    var negatives = 0, negativeHit = 0, right = 0, bare = 0
    for clip in withSubs {
      let frames = clipResults[clip]!
      let every = frames.flatMap { r in lines(clip, r.frame) }
      for start in 0...(frames.count - n) {
        let window = Array(frames[start..<start + n])
        let has = window.contains { !lines(clip, $0.frame).isEmpty }
        let box = area(window.map(\.detections))
        if !has {
          blank += 1
          blankHit += box == nil ? 0 : 1
          continue
        }
        windows += 1
        coverable += every.count
        guard let box else { continue }
        hit += 1
        let p = Rules.padded(box)
        heights.append(p.height * 100)
        func hides(_ area: Box, _ t: Truth) -> Bool {
          min(area.y1, t.box.y1) - max(area.y0, t.box.y0) >= 0.9 * t.box.height
            && area.x0 <= t.box.x0 + 0.01 && area.x1 >= t.box.x1 - 0.01
        }
        covered += every.filter { hides(p, $0) }.count
        bare += every.filter { hides(box.box, $0) }.count
        right += window.contains { r in lines(clip, r.frame).contains { hides(p, $0) } } ? 1 : 0
        let distractors = (byClip[clip] ?? []).filter { t in harmful.contains(t.kind) && window.contains { t.applies(to: $0.frame) } }
        harmed += distractors.contains { p.overlap($0.box) >= 0.5 * $0.box.area } ? 1 : 0
      }
    }
    for clip in without {
      let frames = clipResults[clip]!
      for start in 0...(frames.count - n) {
        negatives += 1
        negativeHit += area(frames[start..<start + n].map(\.detections)) == nil ? 0 : 1
      }
    }
    rows.append([
      "\(n)", name, percent(hit, windows), percent(right, windows), percent(bare, coverable), percent(covered, coverable),
      percent(harmed, hit), f(quantile(heights, 0.5), 0), percent(blankHit, blank), percent(negativeHit, negatives),
    ])
  }
}
table(
  [
    "帧数", "做法", "有字幕时给出区域", "盖住了窗口里的字幕", "12 秒字幕整行盖住（不留余量）", "同左（留余量）", "区域压到台标/标题/弹幕等",
    "区域高中位 %", "窗口里没字幕时仍给出", "无字幕视频仍给出",
  ],
  rows)

print("### 取几帧才不会刚好赶上没字幕（有字幕的视频，按标注）\n")
table(
  ["帧数（间隔 1 秒）", "所有帧都没有字幕的窗口"],
  [1, 2, 3, 5, 8].map { n in
    var total = 0, empty = 0
    for clip in withSubs {
      let frames = clipResults[clip]!
      for start in 0...(frames.count - n) {
        total += 1
        empty += frames[start..<start + n].allSatisfy { lines(clip, $0.frame).isEmpty } ? 1 : 0
      }
    }
    return ["\(n)", ratio(empty, total)]
  })
