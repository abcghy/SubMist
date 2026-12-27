import CoreGraphics
import Foundation
import ScreenCaptureKit
import SubMistCore
import Vision

/// Captures still frames of a single player window via ScreenCaptureKit and runs Vision OCR in memory.
/// Never touches permissions or ScreenCaptureKit until `detect` is explicitly invoked after `ScreenCapturePermission` grants access.
/// Captured images and recognised text stay strictly in memory and are released immediately after each frame.
struct SubtitleOCR: Sendable {
  /// Captures a single frame of `windowID` (excluding SubMist's own overlay panels), or returns nil if unavailable.
  typealias FrameCapture = @Sendable (_ windowID: Int) async -> CGImage?
  /// Runs OCR on a single captured frame and returns normalised top-left observations.
  typealias TextRecognizer = @Sendable (_ image: CGImage) -> [OCRTextBox]

  var frameCount: Int
  var frameInterval: TimeInterval
  var captureFrame: FrameCapture
  var recognizeFrame: TextRecognizer
  var options: SubtitleDetectionOptions

  init(
    frameCount: Int = SubtitleDetector.defaultFrameCount,
    frameInterval: TimeInterval = SubtitleDetector.defaultFrameInterval,
    options: SubtitleDetectionOptions = SubtitleDetectionOptions(),
    captureFrame: @escaping FrameCapture = { await SubtitleOCR.captureWindowFrame(windowID: $0) },
    recognizeFrame: @escaping TextRecognizer = { SubtitleOCR.recognize($0) }
  ) {
    self.frameCount = max(1, frameCount)
    self.frameInterval = max(0, frameInterval)
    self.options = options
    self.captureFrame = captureFrame
    self.recognizeFrame = recognizeFrame
  }

  /// Samples multiple frames of the player window returned by `windowProvider` and locates its subtitle region.
  /// `windowProvider` is called before each frame so resizing or window replacement mid-scan stays accurate.
  func detect(
    windowProvider: @MainActor @escaping () -> WindowSnapshot?
  ) async -> SubtitleDetectionResult? {
    var sampledFrames: [[OCRTextBox]] = []
    var lastSize: Size?

    for index in 0..<frameCount {
      if Task.isCancelled { return nil }
      if index > 0 && frameInterval > 0 {
        let nanoseconds = UInt64((frameInterval * 1_000_000_000).rounded())
        try? await Task.sleep(nanoseconds: nanoseconds)
        if Task.isCancelled { return nil }
      }

      guard let snapshot = await windowProvider() else { return nil }
      let playerSize = Size(width: snapshot.frame.width, height: snapshot.frame.height)
      lastSize = playerSize

      let observations = await captureAndRecognize(windowID: snapshot.id)
      if Task.isCancelled { return nil }
      sampledFrames.append(observations)

      var frameOptions = options
      if playerSize.height > 0 {
        frameOptions.aspectRatio = playerSize.width / playerSize.height
      }
      if SubtitleDetector.shouldStopEarly(frames: sampledFrames, playerSize: playerSize, options: frameOptions) {
        return SubtitleDetector.detect(frames: sampledFrames, playerSize: playerSize, options: frameOptions)
      }
    }

    var finalOptions = options
    if let lastSize, lastSize.height > 0 {
      finalOptions.aspectRatio = lastSize.width / lastSize.height
    }
    return SubtitleDetector.detect(frames: sampledFrames, playerSize: lastSize, options: finalOptions)
  }

  private func captureAndRecognize(windowID: Int) async -> [OCRTextBox] {
    guard let image = await captureFrame(windowID) else { return [] }
    if Task.isCancelled { return [] }
    let recognizer = recognizeFrame
    return await Task.detached(priority: .userInitiated) {
      autoreleasepool {
        recognizer(image)
      }
    }.value
  }

  /// Captures only `windowID` directly via `SCContentFilter(desktopIndependentWindow:)`,
  /// so SubMist's own blur panel stays covering the subtitles on screen without blocking OCR.
  static func captureWindowFrame(windowID: Int) async -> CGImage? {
    do {
      let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
      guard let scWindow = content.windows.first(where: { Int($0.windowID) == windowID }) else { return nil }
      let filter = SCContentFilter(desktopIndependentWindow: scWindow)
      let config = SCStreamConfiguration()
      config.showsCursor = false
      config.capturesAudio = false
      config.scalesToFit = true
      // Keep crisp resolution for small CJK strokes while capping extreme Retina sizes to stay well under ~100 ms/frame.
      let rawWidth = max(1.0, Double(scWindow.frame.width))
      let rawHeight = max(1.0, Double(scWindow.frame.height))
      let scale = min(2.0, 2560.0 / max(rawWidth, 1.0))
      let effectiveScale = max(1.0, scale)
      config.width = max(1, Int((rawWidth * effectiveScale).rounded()))
      config.height = max(1, Int((rawHeight * effectiveScale).rounded()))
      return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    } catch {
      return nil
    }
  }

  /// Runs accurate Vision text recognition with automatic language detection (required so Japanese is never dropped).
  static func recognize(_ image: CGImage) -> [OCRTextBox] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.automaticallyDetectsLanguage = true
    request.usesLanguageCorrection = false

    let handler = VNImageRequestHandler(cgImage: image, options: [:])
    do {
      try handler.perform([request])
    } catch {
      return []
    }

    return (request.results ?? []).compactMap { observation in
      guard let candidate = observation.topCandidates(1).first else { return nil }
      let rect = observation.boundingBox
      let box = SubtitleDetector.areaFromVisionBoundingBox(
        x: Double(rect.minX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
      return OCRTextBox(box: box, text: candidate.string, confidence: Double(candidate.confidence))
    }
  }
}
