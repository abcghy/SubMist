import CoreGraphics
import Foundation
import Vision

public struct OCRConfig {
  public var name: String
  public var fast = false
  public var languages: [String]?
  public var detectLanguage = false
  public var correction = false
  /// Fraction of the image height; 0 keeps Vision's default.
  public var minimumTextHeight: Float = 0
  /// Only look at the bottom part of the frame, as a fraction of its height.
  public var bottom: Double?
  /// Scale the frame to this width first, as a smaller player window would give.
  public var width: Int?
  /// Also scale smaller frames up to `width`, to time what a Retina full screen capture costs.
  public var enlarge = false
  /// Find text boxes without reading them.
  public var boxesOnly = false

  public static let all: [OCRConfig] = [
    // What a request does when nothing about languages is set.
    OCRConfig(name: "default"),
    OCRConfig(name: "auto", detectLanguage: true),
    OCRConfig(name: "zh", languages: ["zh-Hans", "en-US"]),
    OCRConfig(name: "zht", languages: ["zh-Hant", "en-US"]),
    OCRConfig(name: "ja", languages: ["ja-JP", "en-US"]),
    OCRConfig(name: "cjk", languages: ["zh-Hans", "zh-Hant", "ja-JP", "en-US"]),
    OCRConfig(name: "jcjk", languages: ["ja-JP", "zh-Hans", "zh-Hant", "en-US"]),
    OCRConfig(name: "cjk+correction", languages: ["zh-Hans", "zh-Hant", "ja-JP", "en-US"], correction: true),
    OCRConfig(name: "fast", fast: true, languages: ["en-US"]),
    OCRConfig(name: "rects", boxesOnly: true),
    OCRConfig(name: "cjk@1280", languages: ["zh-Hans", "zh-Hant", "ja-JP", "en-US"], width: 1280),
    OCRConfig(name: "cjk@854", languages: ["zh-Hans", "zh-Hant", "ja-JP", "en-US"], width: 854),
    OCRConfig(name: "cjk@640", languages: ["zh-Hans", "zh-Hant", "ja-JP", "en-US"], width: 640),
    OCRConfig(name: "cjk-bottom45", languages: ["zh-Hans", "zh-Hant", "ja-JP", "en-US"], bottom: 0.45),
    OCRConfig(name: "cjk-min2.5", languages: ["zh-Hans", "zh-Hant", "ja-JP", "en-US"], minimumTextHeight: 0.025),
    OCRConfig(name: "auto@1280", detectLanguage: true, width: 1280),
    OCRConfig(name: "auto@854", detectLanguage: true, width: 854),
    OCRConfig(name: "auto@640", detectLanguage: true, width: 640),
    OCRConfig(name: "auto-bottom45", detectLanguage: true, bottom: 0.45),
    OCRConfig(name: "auto@3840", detectLanguage: true, width: 3840, enlarge: true),
  ]
}

/// Runs Vision once. `milliseconds` covers only the request, not decoding or scaling.
public func recognize(_ image: CGImage, _ config: OCRConfig) -> (detections: [Detection], milliseconds: Double) {
  let input = config.width.map { $0 < image.width || config.enlarge ? scaled(image, width: $0) : image } ?? image
  let request: VNImageBasedRequest
  let text = VNRecognizeTextRequest()
  let boxes = VNDetectTextRectanglesRequest()
  if config.boxesOnly {
    request = boxes
  } else {
    text.recognitionLevel = config.fast ? .fast : .accurate
    text.usesLanguageCorrection = config.correction
    text.automaticallyDetectsLanguage = config.detectLanguage
    if let l = config.languages { text.recognitionLanguages = l }
    if config.minimumTextHeight > 0 { text.minimumTextHeight = config.minimumTextHeight }
    request = text
  }
  if let b = config.bottom { request.regionOfInterest = CGRect(x: 0, y: 0, width: 1, height: b) }
  let start = DispatchTime.now()
  try! VNImageRequestHandler(cgImage: input).perform([request])
  let ms = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6

  // Vision's boxes are relative to the region of interest, origin at the bottom left.
  let roi = request.regionOfInterest
  func box(_ r: CGRect) -> Box {
    Box(
      roi.minX + r.minX * roi.width, 1 - (roi.minY + r.maxY * roi.height),
      roi.minX + r.maxX * roi.width, 1 - (roi.minY + r.minY * roi.height))
  }
  if config.boxesOnly {
    return ((boxes.results ?? []).map { Detection(text: "", box: box($0.boundingBox), confidence: Double($0.confidence)) }, ms)
  }
  return (
    (text.results ?? []).compactMap { o in
      o.topCandidates(1).first.map { Detection(text: $0.string, box: box(o.boundingBox), confidence: Double($0.confidence)) }
    }, ms)
}
