// ocr [config ...]: runs Vision over every frame, one at a time so the timings mean something.
// The output holds recognised text of other people's videos, so it stays in the samples directory.
import AppKit
import Lib

let wanted = Set(CommandLine.arguments.dropFirst())
let configs = OCRConfig.all.filter { wanted.isEmpty || wanted.contains($0.name) }
let all = clips()
try! FileManager.default.createDirectory(atPath: samples + "/results", withIntermediateDirectories: true)

/// Decodes into a plain bitmap, so that PNG decoding is not part of the measured time.
func decoded(_ path: String) -> CGImage {
  let image = load(path)!
  return scaled(image, width: image.width)
}

for config in configs {
  // The first call loads the model. It is printed apart and left out of the results.
  let first = recognize(decoded(all[0].frames[0]), config).milliseconds
  var out: [FrameResult] = []
  let start = Date()
  for clip in all {
    for (i, path) in clip.frames.enumerated() {
      autoreleasepool {
        let image = decoded(path)
        let r = recognize(image, config)
        out.append(
          FrameResult(
            clip: clip.name, frame: i + 1, milliseconds: r.milliseconds, width: image.width, height: image.height,
            detections: r.detections))
      }
    }
  }
  try! JSONEncoder().encode(out).write(to: URL(fileURLWithPath: "\(samples)/results/\(config.name).json"))
  print(
    config.name, out.count, "frames",
    String(format: "%.0f s, first call %.0f ms", -start.timeIntervalSinceNow, first))
  fflush(stdout)
}
