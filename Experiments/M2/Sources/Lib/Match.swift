import Foundation

/// How well the detections cover one annotated subtitle line.
public struct Match {
  public var union: Box?
  /// Fraction of the line's width that is covered, ignoring 1% of the frame at each end, which is
  /// about the precision of the hand annotation.
  public var across: Double
  /// Fraction of the line's height that is covered.
  public var down: Double
  public var located: Bool { across >= 0.9 && down >= 0.6 }
}

public func match(_ line: Box, _ detections: [Detection]) -> Match {
  // Most of the box has to lie within the line, so that a logo right next to it is not counted.
  let near = detections.filter {
    abs($0.box.midY - line.midY) <= line.height * 0.6
      && min($0.box.x1, line.x1) - max($0.box.x0, line.x0) >= 0.5 * $0.box.width
  }
  guard var union = near.first?.box else { return Match(union: nil, across: 0, down: 0) }
  for d in near { union = union.union(d.box) }
  let slack = min(0.01, line.width / 4)
  let across = max(0, min(union.x1, line.x1 - slack) - max(union.x0, line.x0 + slack)) / (line.width - 2 * slack)
  let down = max(0, min(union.y1, line.y1) - max(union.y0, line.y0)) / line.height
  return Match(union: union, across: across, down: down)
}

/// What a detection is, according to the annotation: "sub", a distractor kind, or "unmatched".
public func kind(of d: Box, _ truth: [Truth]) -> String {
  if truth.contains(where: { $0.kind == "sub" && $0.box.expanded(0.015, 0.012).overlap(d) >= 0.5 * d.area }) {
    return "sub"
  }
  return truth.first { $0.kind != "sub" && $0.box.overlap(d) >= 0.5 * d.area }?.kind ?? "unmatched"
}
