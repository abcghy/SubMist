// render <clip.mp4> <en.srt> <zh.srt> <clip start in the film> <out.mp4>: burns bilingual subtitles into the clip.
import AppKit
import Shared
let a = CommandLine.arguments, start = Double(a[4])!, dir = NSTemporaryDirectory() + "m0-cues"
try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
let zh = srt(a[3]), size = CGSize(width: 1920, height: 1080)
var inputs = ["-i", a[1]], chain = "[0:v]scale=1920:-2,pad=1920:1080:0:(oh-ih)/2[v0]", n = 0
for c in srt(a[2]) where c.from > start && c.to < start + 88 {
  let z = zh.first { abs($0.from - c.from) < 0.3 }?.text
  let (img, rects) = draw([c.text] + (z.map { [$0] } ?? []), .outline, size: 44, canvas: size, y: 800, on: nil)
  n += 1; save(img, "\(dir)/\(n).png"); inputs += ["-i", "\(dir)/\(n).png"]
  chain += ";[v\(n-1)][\(n):v]overlay=0:0:enable='between(t,\(c.from-start),\(c.to-start))'[v\(n)]"
  print(String(format: "%.1f-%.1f", c.from-start, c.to-start), c.text, "|", z ?? "-", rects.map { "\(Int($0.minX)),\(Int($0.minY)),\(Int($0.width))x\(Int($0.height))" })
}
let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
p.arguments = ["ffmpeg", "-nostdin", "-loglevel", "error", "-y"] + inputs + ["-filter_complex", chain, "-map", "[v\(n)]", "-c:v", "h264_videotoolbox", "-b:v", "12M", "-pix_fmt", "yuv420p", a[5]]
try! p.run(); p.waitUntilExit(); exit(p.terminationStatus)
