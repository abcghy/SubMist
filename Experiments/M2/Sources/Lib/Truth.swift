import Foundation

public struct Truth {
  public var clip: String
  public var frames: Set<Int>?  // nil means every frame
  public var kind: String
  public var box: Box
  public var language: String
  public func applies(to frame: Int) -> Bool { frames?.contains(frame) ?? true }
}

/// Reads truth.tsv. Boxes there are in percent.
public func truths(_ path: String) -> [Truth] {
  guard let file = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
  return file.split(separator: "\n").compactMap { line in
    let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
    guard !line.hasPrefix("#"), f.count >= 7 else { return nil }
    var frames: Set<Int>?
    if f[1] != "all" {
      var set = Set<Int>()
      for part in f[1].split(separator: ",") {
        let ends = part.split(separator: "-").map { Int($0)! }
        set.formUnion(ends[0]...ends.last!)
      }
      frames = set
    }
    let n = f[3...6].map { Double($0)! / 100 }
    return Truth(clip: f[0], frames: frames, kind: f[2], box: Box(n[0], n[1], n[2], n[3]), language: f.count > 7 ? f[7] : "")
  }
}

/// Hand-annotated boxes of the real samples, followed by the exact ones `synth` wrote.
public func allTruths() -> [Truth] {
  truths("truth.tsv") + truths(samples + "/synth_truth.tsv")
}

public struct FrameResult: Codable {
  public var clip: String
  public var frame: Int
  public var milliseconds: Double
  public var width: Int
  public var height: Int
  public var detections: [Detection]
  public init(clip: String, frame: Int, milliseconds: Double, width: Int, height: Int, detections: [Detection]) {
    (self.clip, self.frame, self.milliseconds, self.width, self.height, self.detections) =
      (clip, frame, milliseconds, width, height, detections)
  }
}

public func results(_ config: String) -> [FrameResult] {
  guard let data = FileManager.default.contents(atPath: "\(samples)/results/\(config).json") else { return [] }
  return try! JSONDecoder().decode([FrameResult].self, from: data)
}
