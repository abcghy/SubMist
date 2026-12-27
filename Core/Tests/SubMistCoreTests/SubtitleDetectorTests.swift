import SubMistCore
import Testing

private func obs(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ text: String, confidence: Double = 0.95) -> OCRTextBox {
  OCRTextBox(box: RelativeArea(x: x, y: y, width: w, height: h), text: text, confidence: confidence)
}

@Test func emptyOrNoSubtitleFramesReturnNil() {
  #expect(SubtitleDetector.detect(frames: []) == nil)
  #expect(SubtitleDetector.detect(frames: [[], [], []]) == nil)
}

@Test func filtersOutLogosWatermarksControlsAndTinyPageText() {
  let noiseFrame: [OCRTextBox] = [
    // Top-right channel logo
    obs(0.82, 0.04, 0.14, 0.05, "CCTV-4"),
    // Top-left watermark
    obs(0.03, 0.05, 0.12, 0.05, "WATERMARK", confidence: 0.3),
    // Bottom-left player timestamp (too small)
    obs(0.42, 0.94, 0.16, 0.016, "01:23 / 10:00"),
    // Webpage title outside video (too small)
    obs(0.20, 0.02, 0.55, 0.018, "Recommended Video Title"),
    // Single-character noise in the middle
    obs(0.49, 0.82, 0.02, 0.05, "A"),
  ]
  let frames = Array(repeating: noiseFrame, count: 5)
  #expect(SubtitleDetector.detect(frames: frames) == nil)
}

@Test func excludesHorizontallyScrollingDanmakuAndKeepsSubtitles() {
  let frames: [[OCRTextBox]] = [
    [
      obs(0.70, 0.12, 0.18, 0.045, "前方高能预警"),
      obs(0.84, 0.04, 0.12, 0.045, "B站直播"),
      obs(0.32, 0.84, 0.36, 0.06, "今天天气真不错"),
    ],
    [
      obs(0.52, 0.12, 0.18, 0.045, "前方高能预警"),
      obs(0.84, 0.04, 0.12, 0.045, "B站直播"),
      obs(0.30, 0.84, 0.40, 0.06, "我们一起去散步吧"),
    ],
    [
      obs(0.34, 0.12, 0.18, 0.045, "前方高能预警"),
      obs(0.84, 0.04, 0.12, 0.045, "B站直播"),
      obs(0.35, 0.84, 0.30, 0.06, "好主意"),
    ],
  ]

  // Danmaku alone is dropped completely.
  let danmakuOnly = frames.map { $0.filter { $0.box.y < 0.2 } }
  #expect(SubtitleDetector.detect(frames: danmakuOnly) == nil)

  // Two-character scrolling danmaku is also excluded.
  let shortDanmaku: [[OCRTextBox]] = [
    [obs(0.56, 0.15, 0.08, 0.045, "哈哈")],
    [obs(0.42, 0.15, 0.08, 0.045, "哈哈")],
    [obs(0.30, 0.15, 0.08, 0.045, "哈哈")],
  ]
  #expect(SubtitleDetector.detect(frames: shortDanmaku) == nil)

  // With both danmaku, corner logo, and subtitles present, only subtitles are chosen.
  let result = SubtitleDetector.detect(frames: frames)
  #expect(result != nil)
  if let result {
    #expect(result.hasTextChanged)
    #expect(!result.needsConfirmation)
    #expect(result.observedFrameCount == 3)
    #expect(result.rawBox.y > 0.80 && result.rawBox.y < 0.86)
    #expect(result.area.x <= 0.20 && result.area.width >= 0.60)
    #expect(result.area.y < result.rawBox.y && result.area.y + result.area.height > result.rawBox.y + result.rawBox.height)
  }
}

@Test func findsIntermittentSubtitlesWhenSomeFramesAreSilent() {
  let frames: [[OCRTextBox]] = [
    [],
    [],
    [obs(0.30, 0.83, 0.40, 0.055, "Hello there, welcome back.")],
    [],
    [obs(0.28, 0.83, 0.44, 0.055, "Let us get started right now.")],
  ]
  let result = SubtitleDetector.detect(frames: frames)
  #expect(result != nil)
  #expect(result?.observedFrameCount == 2)
  #expect(result?.hasTextChanged == true)
  #expect(result?.needsConfirmation == false)
}

@Test func joinsSplitFragmentsOnSameLine() {
  let fragments = [
    obs(0.28, 0.84, 0.18, 0.055, "Hello,"),
    obs(0.48, 0.842, 0.22, 0.054, "how are you?"),
  ]
  let joined = SubtitleDetector.joined(fragments, aspectRatio: 16.0 / 9.0)
  #expect(joined.count == 1)
  #expect(joined[0].box.x == 0.28)
  #expect(abs((joined[0].box.x + joined[0].box.width) - 0.70) < 0.001)
}

@Test func groupsBilingualTwoLineSubtitlesAndClassifiesLanguages() {
  let frames: [[OCRTextBox]] = [
    [
      obs(0.32, 0.78, 0.36, 0.048, "今日はいい天気ですね"),
      obs(0.35, 0.84, 0.30, 0.048, "今天天气真好啊"),
    ],
    [
      obs(0.30, 0.78, 0.40, 0.048, "一緒に公園へ行きましょう"),
      obs(0.33, 0.84, 0.34, 0.048, "我们一起去公园吧"),
    ],
    [
      obs(0.34, 0.78, 0.32, 0.048, "とても楽しみです"),
      obs(0.36, 0.84, 0.28, 0.048, "非常期待"),
    ],
  ]

  let result = SubtitleDetector.detect(frames: frames)
  #expect(result != nil)
  if let result {
    #expect(result.lines.count == 2)
    #expect(result.lines[0].dominantLanguage == .japanese)
    #expect(result.lines[1].dominantLanguage == .chinese)
    #expect(result.hasTextChanged)
    #expect(!result.needsConfirmation)
    // Area must cover both lines with vertical padding.
    #expect(result.area.y < 0.78)
    #expect(result.area.y + result.area.height > 0.888)
  }

  #expect(SubtitleLanguage.detect(in: "Good morning everyone") == .other)
  #expect(SubtitleLanguage.detect(in: "这是一句中文字幕") == .chinese)
  #expect(SubtitleLanguage.detect(in: "これは日本語の字幕です") == .japanese)
}

@Test func paddingProvidesHorizontalAndVerticalRoomWithinWindowBounds() {
  // Short subtitle near the middle gets at least 60% width.
  let short = SubtitleDetector.padded(box: RelativeArea(x: 0.44, y: 0.85, width: 0.12, height: 0.05), lineHeight: 0.05)
  #expect(abs(short.width - 0.60) < 0.001)
  #expect(abs(short.x - 0.20) < 0.001)
  #expect(abs(short.y - 0.8375) < 0.001)
  #expect(abs(short.height - 0.075) < 0.001)

  // Very wide subtitle near the bottom clamps safely inside [0, 1] and <= 96% width.
  let wide = SubtitleDetector.padded(box: RelativeArea(x: 0.05, y: 0.94, width: 0.90, height: 0.06), lineHeight: 0.06)
  #expect(wide.x >= 0.02 - 0.0001)
  #expect(wide.x + wide.width <= 0.98 + 0.0001)
  #expect(wide.y >= 0.0 && wide.y + wide.height <= 1.0)

  // Small player window enforces minimum blur bar size (160 x 36 pt).
  let smallPlayer = Size(width: 400, height: 225)
  let smallBox = SubtitleDetector.padded(
    box: RelativeArea(x: 0.40, y: 0.85, width: 0.20, height: 0.04), lineHeight: 0.04, playerSize: smallPlayer)
  let resolved = smallBox.resolved(in: Rect(x: 0, y: 0, width: smallPlayer.width, height: smallPlayer.height))
  #expect(resolved.width >= Rect.minimumAreaWidth - 0.01)
  #expect(resolved.height >= Rect.minimumAreaHeight - 0.01)
}

@Test func staticCandidatePolicyControlsConfirmationBehavior() {
  let staticLine = obs(0.25, 0.84, 0.50, 0.055, "Breaking News Live")
  let jitterLine = obs(0.25, 0.84, 0.50, 0.055, "Breaking News Llve")  // 1-char OCR jitter
  let frames = [[staticLine], [jitterLine], [staticLine], [staticLine], [jitterLine]]

  let confirm = SubtitleDetector.detect(
    frames: frames, options: SubtitleDetectionOptions(staticPolicy: .confirmInAdjustMode))
  #expect(confirm != nil)
  #expect(confirm?.hasTextChanged == false)
  #expect(confirm?.needsConfirmation == true)

  let direct = SubtitleDetector.detect(
    frames: frames, options: SubtitleDetectionOptions(staticPolicy: .applyDirectly))
  #expect(direct != nil)
  #expect(direct?.needsConfirmation == false)

  let rejected = SubtitleDetector.detect(
    frames: frames, options: SubtitleDetectionOptions(staticPolicy: .rejectAsNotFound))
  #expect(rejected == nil)
}

@Test func earlyStopTriggersOnlyOnHighConfidenceChangingLowerSubtitles() {
  let changingFrames: [[OCRTextBox]] = [
    [obs(0.30, 0.84, 0.40, 0.055, "First subtitle line")],
    [obs(0.30, 0.84, 0.40, 0.055, "Second subtitle line")],
    [obs(0.30, 0.84, 0.40, 0.055, "Third subtitle line")],
  ]
  #expect(!SubtitleDetector.shouldStopEarly(frames: Array(changingFrames.prefix(2))))
  #expect(SubtitleDetector.shouldStopEarly(frames: changingFrames))

  // Static text must NOT stop early so we finish the full sampling window before deciding.
  let staticFrames = Array(repeating: [obs(0.30, 0.84, 0.40, 0.055, "Static Title")], count: 3)
  #expect(!SubtitleDetector.shouldStopEarly(frames: staticFrames))

  // Top text does not early-stop (keep checking in case lower subtitles appear later).
  let topFrames: [[OCRTextBox]] = [
    [obs(0.30, 0.15, 0.40, 0.055, "Top caption one")],
    [obs(0.30, 0.15, 0.40, 0.055, "Top caption two")],
    [obs(0.30, 0.15, 0.40, 0.055, "Top caption three")],
  ]
  #expect(!SubtitleDetector.shouldStopEarly(frames: topFrames))
}

@Test func visionCoordinateConversionAndSecondaryDisplayResolution() {
  // Vision places a subtitle near the bottom (y = 0.08, height = 0.06 in bottom-left coordinates).
  let rel = SubtitleDetector.areaFromVisionBoundingBox(x: 0.25, y: 0.08, width: 0.50, height: 0.06)
  #expect(abs(rel.x - 0.25) < 0.0001)
  #expect(abs(rel.y - 0.86) < 0.0001)
  #expect(abs(rel.width - 0.50) < 0.0001)
  #expect(abs(rel.height - 0.06) < 0.0001)

  // Resolving inside a player window on a secondary display with negative coordinates.
  let secondDisplayPlayer = Rect(x: -1400, y: -300, width: 1000, height: 500)
  let screenRect = rel.resolved(in: secondDisplayPlayer)
  #expect(abs(screenRect.x - (-1150)) < 0.01)
  #expect(abs(screenRect.y - 130) < 0.01)
  #expect(abs(screenRect.width - 500) < 0.01)
  #expect(abs(screenRect.height - 30) < 0.01)
}

@Test func detectionTargetSelectionSkipsSubMistAndTinyWindows() {
  let ownPID = 999
  let submistGuide = WindowSnapshot(id: 1, owner: ownPID, frame: Rect(x: 400, y: 300, width: 460, height: 320), isNormalLevel: true)
  let tinyHelper = WindowSnapshot(id: 2, owner: 200, frame: Rect(x: 100, y: 100, width: 200, height: 100), isNormalLevel: true)
  let player = WindowSnapshot(id: 3, owner: 300, frame: Rect(x: 100, y: 100, width: 960, height: 540), isNormalLevel: true)
  let background = WindowSnapshot(id: 4, owner: 400, frame: Rect(x: 50, y: 50, width: 1200, height: 800), isNormalLevel: true)
  let windows = [submistGuide, tinyHelper, player, background]

  #expect(PlayerTracker.detectionTarget(ownOwner: ownPID, in: windows)?.id == 3)
  #expect(PlayerTracker.detectionTarget(preferredWindowID: 4, ownOwner: ownPID, in: windows)?.id == 4)
  #expect(PlayerTracker.detectionTarget(preferredOwner: 400, ownOwner: ownPID, in: windows)?.id == 4)
  // Falls back when preferred window is gone.
  #expect(PlayerTracker.detectionTarget(preferredWindowID: 777, preferredOwner: 777, ownOwner: ownPID, in: windows)?.id == 3)

  // Two windows of the same app: without an explicit preferred window, the frontmost window wins even if an older one exists behind it.
  let sameAppFront = WindowSnapshot(id: 31, owner: 300, frame: Rect(x: 200, y: 120, width: 800, height: 450), isNormalLevel: true)
  let sameAppBack = WindowSnapshot(id: 30, owner: 300, frame: Rect(x: 100, y: 100, width: 960, height: 540), isNormalLevel: true)
  #expect(PlayerTracker.detectionTarget(ownOwner: ownPID, in: [submistGuide, sameAppFront, sameAppBack])?.id == 31)
}
