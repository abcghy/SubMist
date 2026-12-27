import CoreGraphics
import Foundation

/// A rectangle in fractions of the frame, origin at the top left, y pointing down.
public struct Box: Equatable {
  public var x0, y0, x1, y1: Double
  public init(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) {
    (self.x0, self.y0, self.x1, self.y1) = (x0, y0, x1, y1)
  }
  public var width: Double { max(0, x1 - x0) }
  public var height: Double { max(0, y1 - y0) }
  public var area: Double { width * height }
  public var midX: Double { (x0 + x1) / 2 }
  public var midY: Double { (y0 + y1) / 2 }
  public func overlap(_ o: Box) -> Double {
    Box(max(x0, o.x0), max(y0, o.y0), min(x1, o.x1), min(y1, o.y1)).area
  }
  public func iou(_ o: Box) -> Double {
    let i = overlap(o)
    return i == 0 ? 0 : i / (area + o.area - i)
  }
  public func union(_ o: Box) -> Box { Box(min(x0, o.x0), min(y0, o.y0), max(x1, o.x1), max(y1, o.y1)) }
  public func expanded(_ dx: Double, _ dy: Double) -> Box { Box(x0 - dx, y0 - dy, x1 + dx, y1 + dy) }
}

/// One piece of text Vision found in a frame. Deliberately not Codable: the text is other people's
/// and is only ever compared in memory.
public struct Detection {
  public var text: String
  public var box: Box
  public var confidence: Double
  public init(text: String, box: Box, confidence: Double) {
    (self.text, self.box, self.confidence) = (text, box, confidence)
  }
}
