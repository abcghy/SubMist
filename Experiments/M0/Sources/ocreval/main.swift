// ocreval <frames dir> <en.srt> <zh.srt> <samples dir>: draws known subtitles on real film frames and scores Vision.
import AppKit
import Shared
let a = CommandLine.arguments
let files = try! FileManager.default.contentsOfDirectory(atPath: a[1]).filter { $0.hasSuffix(".png") }.sorted()
let en = srt(a[2]).map(\.text).filter { $0.count > 8 && $0.count < 70 }, zh = srt(a[3]).map(\.text).filter { t in t.unicodeScalars.filter { (0x4E00...0x9FFF).contains($0.value) }.count >= 4 && t.count < 30 }
func load(_ f: String) -> CGImage { NSBitmapImageRep(data: try! Data(contentsOf: URL(fileURLWithPath: a[1] + "/" + f)))!.cgImage! }
func isHan(_ s: String) -> Bool { let u = s.unicodeScalars.filter { !$0.properties.isWhitespace && !CharacterSet.punctuationCharacters.contains($0) }; return Double(u.filter { (0x4E00...0x9FFF).contains($0.value) }.count) > 0.3 * Double(max(1, u.count)) }
var tally: [String: (ok: Int, n: Int)] = [:], lang = (ok: 0, n: 0), extra = 0, misses: [String] = [], blankHits = 0, blankFrames = 0
let lock = NSLock()
func add(_ k: String, _ ok: Bool) { let t = tally[k] ?? (0, 0); tally[k] = (t.ok + (ok ? 1 : 0), t.n + 1) }
let q = OperationQueue(); q.maxConcurrentOperationCount = 3
for (i, f) in files.enumerated() {
  q.addOperation { autoreleasepool {
    let img = load(f), S = CGSize(width: img.width, height: img.height)
    let blank = ocr(img); lock.lock(); blankFrames += 1; blankHits += blank.isEmpty ? 0 : 1; lock.unlock()
    for (k, look) in Look.allCases.enumerated() {
      let pos = [0.80, 0.62, 0.06][(i + k) % 3], posName = ["bottom", "middle", "top"][(i + k) % 3], kind = (i / 3 + k) % 3
      let lines = kind == 0 ? [en[(i*4+k) % en.count]] : kind == 1 ? [zh[(i*4+k) % zh.count]] : [en[(i*4+k) % en.count], zh[(i*4+k) % zh.count]]
      let (pic, truth) = draw(lines, look, size: S.height * 0.05, canvas: S, y: S.height * pos, on: img), hits = ocr(pic)
      lock.lock(); defer { lock.unlock() }
      if i % 12 == 0 { save(pic, "\(a[4])/\(i)-\(look).png") }
      for (t, line) in zip(truth, lines) {
        let m = hits.filter { $0.box.intersects(t) && abs($0.box.midY - t.midY) < t.height * 0.6 }
        let covered = m.isEmpty ? 0 : (min(t.maxX, m.map(\.box.maxX).max()!) - max(t.minX, m.map(\.box.minX).min()!)) / t.width
        let ok = covered > 0.9
        add("all", ok); add("look." + look.rawValue, ok); add("pos." + posName, ok); add(isHan(line) ? "lang.zh" : "lang.en", ok)
        if ok { lang.n += 1; if isHan(m.map(\.text).joined()) == isHan(line) { lang.ok += 1 } } else { misses.append("\(f) \(look) \(posName) cover=\(String(format: "%.2f", covered)) «\(line)»") }
      }
      extra += hits.filter { h in !truth.contains { $0.insetBy(dx: 0, dy: -8).intersects(h.box) } && !blank.contains { $0.box.intersects(h.box) } }.count
    } } }
}
q.waitUntilAllOperationsAreFinished()
print("frames", files.count); for (k, v) in tally.sorted(by: { $0.key < $1.key }) { print(k, "\(v.ok)/\(v.n)", String(format: "%.1f%%", 100 * Double(v.ok) / Double(v.n))) }
print("language told apart", "\(lang.ok)/\(lang.n)"); print("stray hits caused by us", extra); print("frames with text already in the film", "\(blankHits)/\(blankFrames)")
print("misses:"); misses.prefix(12).forEach { print(" ", $0) }
// Timing is measured alone, after the parallel part.
let t = load(files[files.count/2]); let (pic, _) = draw([en[1], zh[1]], .outline, size: 54, canvas: CGSize(width: t.width, height: t.height), y: 850, on: t)
for fast in [false, true] { _ = ocr(pic, fast: fast); let t0 = Date(); for _ in 0..<15 { _ = ocr(pic, fast: fast) }; print(fast ? "fast" : "accurate", String(format: "%.0f ms per frame", Date().timeIntervalSince(t0) * 1000 / 15), "(\(pic.width)x\(pic.height))") }
