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

  #expect(SubtitleLanguage.detect(in: "Good morning everyone") == .english)
  #expect(SubtitleLanguage.detect(in: "Café résumé naïve") == .english)
  #expect(SubtitleLanguage.detect(in: "这是一句中文字幕") == .chinese)
  #expect(SubtitleLanguage.detect(in: "これは日本語の字幕です") == .japanese)
  #expect(SubtitleLanguage.detect(in: "안녕하세요 반갑습니다") == .other)
  #expect(SubtitleLanguage.detect(in: "2026 - 12 - 28") == .other)
}

@Test func languageDetectionHandlesMixedChineseWithEnglishProperNounsAndNumbers() {
  #expect(SubtitleLanguage.detect(in: "我们在 Apple Store 买新手机") == .chinese)
  #expect(SubtitleLanguage.detect(in: "今天用 ChatGPT 写第 3 集脚本") == .chinese)
  #expect(SubtitleLanguage.detect(in: "iPhone 16 发布会") == .chinese)
  #expect(SubtitleLanguage.detect(in: "在 New York 留学三年") == .chinese)
  #expect(SubtitleLanguage.detect(in: "第12集：2026年的故事！") == .chinese)
  // OCR noise turning `一` into prolonged sound mark `ー` must not misclassify Chinese as Japanese.
  #expect(SubtitleLanguage.detect(in: "我们ー起去公园") == .chinese)
  // Japanese with embedded English proper noun stays Japanese.
  #expect(SubtitleLanguage.detect(in: "YouTubeで動画を見る") == .japanese)
  // English quoting a short Chinese proper noun stays English.
  #expect(SubtitleLanguage.detect(in: "He visited 北京 during his summer vacation") == .english)
}

@Test func masksSelectedLanguageInTopChineseBottomEnglishBilingualSubtitles() {
  let frames: [[OCRTextBox]] = [
    [
      obs(0.32, 0.78, 0.36, 0.050, "今天我们去公园散步"),
      obs(0.28, 0.84, 0.44, 0.042, "Today we are going for a walk"),
    ],
    [
      obs(0.34, 0.78, 0.32, 0.050, "天气看起来很不错"),
      obs(0.30, 0.84, 0.40, 0.042, "The weather looks really nice"),
    ],
    [
      obs(0.33, 0.78, 0.34, 0.050, "顺便买一杯咖啡吧"),
      obs(0.29, 0.84, 0.42, 0.042, "Let us grab a cup of coffee"),
    ],
  ]

  let cnOnly = SubtitleDetector.detect(frames: frames, options: SubtitleDetectionOptions(maskLanguage: .chinese))
  #expect(cnOnly != nil)
  if let cnOnly {
    #expect(cnOnly.matchedMaskLanguage)
    #expect(cnOnly.lines.count == 2)
    #expect(cnOnly.matchedLines.count == 1)
    #expect(cnOnly.matchedLines[0].dominantLanguage == .chinese)
    // Covers top Chinese line completely without intruding into bottom English line (y = 0.84).
    #expect(cnOnly.area.y <= 0.78)
    #expect(cnOnly.area.y + cnOnly.area.height >= 0.83)
    #expect(cnOnly.area.y + cnOnly.area.height <= 0.836)
  }

  let enOnly = SubtitleDetector.detect(frames: frames, options: SubtitleDetectionOptions(maskLanguage: .english))
  #expect(enOnly != nil)
  if let enOnly {
    #expect(enOnly.matchedMaskLanguage)
    #expect(enOnly.matchedLines.count == 1)
    #expect(enOnly.matchedLines[0].dominantLanguage == .english)
    // Covers bottom English line completely without intruding into top Chinese line (maxY = 0.83).
    #expect(enOnly.area.y >= 0.834)
    #expect(enOnly.area.y <= 0.84)
    #expect(enOnly.area.y + enOnly.area.height >= 0.882)
  }

  let all = SubtitleDetector.detect(frames: frames, options: SubtitleDetectionOptions(maskLanguage: .all))
  #expect(all != nil)
  if let all {
    #expect(all.matchedMaskLanguage)
    #expect(all.matchedLines.count == 2)
    #expect(all.area.y < 0.78)
    #expect(all.area.y + all.area.height > 0.882)
  }
}

@Test func masksSelectedLanguageInTopEnglishBottomChineseBilingualSubtitles() {
  let frames: [[OCRTextBox]] = [
    [
      obs(0.28, 0.78, 0.44, 0.042, "Good morning everyone"),
      obs(0.34, 0.835, 0.32, 0.050, "大家早上好"),
    ],
    [
      obs(0.26, 0.78, 0.48, 0.042, "Welcome back to the channel"),
      obs(0.32, 0.835, 0.36, 0.050, "欢迎回到本频道"),
    ],
    [
      obs(0.30, 0.78, 0.40, 0.042, "Let us get started"),
      obs(0.35, 0.835, 0.30, 0.050, "我们现在开始吧"),
    ],
  ]

  let cnOnly = SubtitleDetector.detect(frames: frames, options: SubtitleDetectionOptions(maskLanguage: .chinese))
  #expect(cnOnly != nil)
  if let cnOnly {
    #expect(cnOnly.matchedMaskLanguage)
    #expect(cnOnly.matchedLines.map(\.dominantLanguage) == [.chinese])
    // Bottom Chinese is covered; top English (maxY = 0.822) stays clear.
    #expect(cnOnly.area.y >= 0.828)
    #expect(cnOnly.area.y <= 0.835)
    #expect(cnOnly.area.y + cnOnly.area.height >= 0.885)
  }

  let enOnly = SubtitleDetector.detect(frames: frames, options: SubtitleDetectionOptions(maskLanguage: .english))
  #expect(enOnly != nil)
  if let enOnly {
    #expect(enOnly.matchedMaskLanguage)
    #expect(enOnly.matchedLines.map(\.dominantLanguage) == [.english])
    // Top English is covered; bottom Chinese (y = 0.835) stays clear.
    #expect(enOnly.area.y <= 0.78)
    #expect(enOnly.area.y + enOnly.area.height >= 0.822)
    #expect(enOnly.area.y + enOnly.area.height <= 0.829)
  }

  // Instant re-selection from geometry-only lines matches fresh detection.
  if let all = SubtitleDetector.detect(frames: frames) {
    if case .matched(let area, _, _) = all.selection(for: .chinese) {
      #expect(area == cnOnly?.area)
    } else {
      Issue.record("Expected cached Chinese selection to match")
    }
    if case .matched(let area, _, _) = all.selection(for: .english) {
      #expect(area == enOnly?.area)
    } else {
      Issue.record("Expected cached English selection to match")
    }
  }
}

@Test func masksJapaneseAndChineseInEitherOrderAndHandlesAllKanjiJapaneseFrame() {
  // Top Japanese / Bottom Chinese, with one all-Kanji Japanese frame.
  let jpTopFrames: [[OCRTextBox]] = [
    [
      obs(0.32, 0.78, 0.36, 0.048, "今日は東京駅へ行きます"),
      obs(0.34, 0.84, 0.32, 0.048, "今天要去东京站"),
    ],
    [
      obs(0.36, 0.78, 0.28, 0.048, "東京駅到着"),  // All-Kanji frame on Japanese row
      obs(0.36, 0.84, 0.28, 0.048, "到达东京站"),
    ],
    [
      obs(0.30, 0.78, 0.40, 0.048, "とても楽しみにしています"),
      obs(0.35, 0.84, 0.30, 0.048, "非常期待"),
    ],
  ]

  let jpTopMaskJP = SubtitleDetector.detect(frames: jpTopFrames, options: SubtitleDetectionOptions(maskLanguage: .japanese))
  let jpTopMaskCN = SubtitleDetector.detect(frames: jpTopFrames, options: SubtitleDetectionOptions(maskLanguage: .chinese))
  #expect(jpTopMaskJP?.matchedMaskLanguage == true)
  #expect(jpTopMaskJP?.area.y ?? 1 < 0.78)
  #expect((jpTopMaskJP?.area.y ?? 0) + (jpTopMaskJP?.area.height ?? 0) <= 0.835)
  #expect(jpTopMaskCN?.matchedMaskLanguage == true)
  #expect(jpTopMaskCN?.area.y ?? 0 >= 0.833)

  // Reversed order: Top Chinese / Bottom Japanese.
  let cnTopFrames: [[OCRTextBox]] = [
    [
      obs(0.34, 0.78, 0.32, 0.048, "今天要去东京站"),
      obs(0.32, 0.84, 0.36, 0.048, "今日は東京駅へ行きます"),
    ],
    [
      obs(0.35, 0.78, 0.30, 0.048, "我们一起吃拉面吧"),
      obs(0.31, 0.84, 0.38, 0.048, "一緒にラーメンを食べましょう"),
    ],
  ]
  let cnTopMaskJP = SubtitleDetector.detect(frames: cnTopFrames, options: SubtitleDetectionOptions(maskLanguage: .japanese))
  let cnTopMaskCN = SubtitleDetector.detect(frames: cnTopFrames, options: SubtitleDetectionOptions(maskLanguage: .chinese))
  #expect(cnTopMaskCN?.matchedMaskLanguage == true)
  #expect((cnTopMaskCN?.area.y ?? 0) + (cnTopMaskCN?.area.height ?? 0) <= 0.835)
  #expect(cnTopMaskJP?.matchedMaskLanguage == true)
  #expect(cnTopMaskJP?.area.y ?? 0 >= 0.833)
}

@Test func tightBilingualPaddingAndMinimumHeightExpandAwayFromPreservedLine() {
  // Two tightly stacked lines (only 0.002 gap) on a compact 800×450 player where minRelH = 36/450 = 0.08.
  let compactPlayer = Size(width: 800, height: 450)
  let frames: [[OCRTextBox]] = [
    [
      obs(0.30, 0.780, 0.40, 0.050, "我们在 Apple Store 见面"),
      obs(0.28, 0.832, 0.44, 0.046, "Let us meet at the Apple Store"),
    ],
    [
      obs(0.32, 0.780, 0.36, 0.050, "下午三点准时出发"),
      obs(0.30, 0.832, 0.40, 0.046, "Leaving on time at three"),
    ],
  ]

  // Masking top Chinese expands upward to satisfy 36 pt minimum without crossing midpoint 0.831 into English (y = 0.832).
  let topMask = SubtitleDetector.detect(
    frames: frames, playerSize: compactPlayer, options: SubtitleDetectionOptions(maskLanguage: .chinese))
  #expect(topMask != nil)
  if let topMask {
    #expect(topMask.matchedMaskLanguage)
    let bottomEdge = topMask.area.y + topMask.area.height
    #expect(bottomEdge <= 0.8311)
    #expect(topMask.area.height * compactPlayer.height >= Rect.minimumAreaHeight - 0.1)
  }

  // Masking bottom English expands downward to satisfy 36 pt minimum without crossing midpoint 0.831 into Chinese (maxY = 0.830).
  let bottomMask = SubtitleDetector.detect(
    frames: frames, playerSize: compactPlayer, options: SubtitleDetectionOptions(maskLanguage: .english))
  #expect(bottomMask != nil)
  if let bottomMask {
    #expect(bottomMask.matchedMaskLanguage)
    #expect(bottomMask.area.y >= 0.8309)
    #expect(bottomMask.area.height * compactPlayer.height >= Rect.minimumAreaHeight - 0.1)
  }
}

@Test func joinsHorizontalFragmentsPerLanguageRowAndSupportsMultiLineSameLanguage() {
  // Two Chinese lines (with horizontal fragments) stacked above one English line.
  let frames: [[OCRTextBox]] = [
    [
      obs(0.25, 0.73, 0.22, 0.046, "第一行中文"),
      obs(0.50, 0.73, 0.22, 0.046, "被空格拆开了"),
      obs(0.30, 0.785, 0.40, 0.046, "这是第二行中文字幕"),
      obs(0.26, 0.845, 0.48, 0.042, "This is the English translation below"),
    ],
    [
      obs(0.28, 0.73, 0.44, 0.046, "下一句第一行中文"),
      obs(0.32, 0.785, 0.36, 0.046, "下一句第二行中文"),
      obs(0.28, 0.845, 0.44, 0.042, "Here is the next English subtitle"),
    ],
  ]

  let cnOnly = SubtitleDetector.detect(frames: frames, options: SubtitleDetectionOptions(maskLanguage: .chinese))
  #expect(cnOnly != nil)
  if let cnOnly {
    #expect(cnOnly.lines.count == 3)
    #expect(cnOnly.matchedLines.count == 2)
    #expect(cnOnly.area.y <= 0.73)
    #expect(cnOnly.area.y + cnOnly.area.height >= 0.831)
    #expect(cnOnly.area.y + cnOnly.area.height <= 0.839)
  }

  let enOnly = SubtitleDetector.detect(frames: frames, options: SubtitleDetectionOptions(maskLanguage: .english))
  #expect(enOnly != nil)
  if let enOnly {
    #expect(enOnly.matchedLines.count == 1)
    #expect(enOnly.area.y >= 0.837)
    #expect(enOnly.area.y + enOnly.area.height >= 0.887)
  }
}

@Test func reportsLanguageNotFoundGracefullyAndDelaysEarlyStopUntilTargetAppears() {
  let englishOnlyFrames: [[OCRTextBox]] = [
    [obs(0.28, 0.84, 0.44, 0.05, "Hello and welcome back")],
    [obs(0.28, 0.84, 0.44, 0.05, "Today we review the new release")],
    [obs(0.28, 0.84, 0.44, 0.05, "Let us take a closer look")],
  ]

  let result = SubtitleDetector.detect(frames: englishOnlyFrames, options: SubtitleDetectionOptions(maskLanguage: .chinese))
  #expect(result != nil)
  if let result {
    #expect(!result.matchedMaskLanguage)
    #expect(result.maskedArea == nil)
    #expect(result.matchedLines.isEmpty)
    #expect(result.availableLanguages == [.english])
    // Switching to `.all` or `.english` from the same lines succeeds immediately.
    if case .matched(let allArea, _, let matched) = result.selection(for: .all) {
      #expect(matched.count == 1)
      #expect(allArea.y < 0.84)
    } else {
      Issue.record("Expected `.all` fallback to match")
    }
    if case .languageNotFound(let available) = result.selection(for: .japanese) {
      #expect(available == [.english])
    } else {
      Issue.record("Expected `.japanese` to report languageNotFound")
    }
  }

  // Must not stop early when the requested language has not appeared yet.
  #expect(!SubtitleDetector.shouldStopEarly(frames: englishOnlyFrames, options: SubtitleDetectionOptions(maskLanguage: .chinese)))
  #expect(SubtitleDetector.shouldStopEarly(frames: englishOnlyFrames, options: SubtitleDetectionOptions(maskLanguage: .english)))
}

@Test func coversTargetLanguageAcrossVerticalLineCountShiftsInBothOrders() {
  // P1 #1 regression: top-CN / bottom-EN anchored to the bottom. When long English wraps to 2 lines (y=0.78, 0.84),
  // Chinese shifts up to y=0.72; on short English frames, Chinese drops to y=0.78.
  // Even when long frames outnumber short frames (long, long, short), Chinese-only MUST cover BOTH y=0.72 and y=0.78.
  let cnTopShiftingFrames: [[OCRTextBox]] = [
    [
      obs(0.32, 0.72, 0.36, 0.048, "今天天气真的很不错"),
      obs(0.24, 0.78, 0.52, 0.044, "The weather today is really wonderful"),
      obs(0.28, 0.84, 0.44, 0.044, "and perfect for a long walk"),
    ],
    [
      obs(0.30, 0.72, 0.40, 0.048, "我们去公园喝杯咖啡吧"),
      obs(0.24, 0.78, 0.52, 0.044, "Let us head over to the park soon"),
      obs(0.30, 0.84, 0.40, 0.044, "and grab a warm cup of coffee"),
    ],
    [
      obs(0.34, 0.78, 0.32, 0.048, "今天天气真的很不错"),
      obs(0.30, 0.84, 0.40, 0.044, "The weather is great"),
    ],
  ]

  let cnOnly = SubtitleDetector.detect(frames: cnTopShiftingFrames, options: SubtitleDetectionOptions(maskLanguage: .chinese))
  #expect(cnOnly != nil)
  if let cnOnly {
    #expect(cnOnly.matchedMaskLanguage)
    // Must cover both long-frame Chinese (0.72...0.768) and short-frame Chinese (0.78...0.828),
    // while stopping cleanly above the bottom English-only line (0.84).
    #expect(cnOnly.area.y <= 0.72)
    #expect(cnOnly.area.y + cnOnly.area.height >= 0.828)
    #expect(cnOnly.area.y + cnOnly.area.height <= 0.836)
  }

  let enOnly = SubtitleDetector.detect(frames: cnTopShiftingFrames, options: SubtitleDetectionOptions(maskLanguage: .english))
  #expect(enOnly != nil)
  if let enOnly {
    #expect(enOnly.matchedMaskLanguage)
    // Must cover both English lines (0.78...0.884) while leaving the top Chinese-only band (0.72...0.768) clear.
    #expect(enOnly.area.y >= 0.772)
    #expect(enOnly.area.y <= 0.78)
    #expect(enOnly.area.y + enOnly.area.height >= 0.884)
  }

  // Reversed bilingual order: JP top / CN bottom where CN wraps on frame 2, pushing JP up to y=0.72.
  let jpTopShiftingFrames: [[OCRTextBox]] = [
    [
      obs(0.32, 0.78, 0.36, 0.048, "今日は東京駅へ行きます"),
      obs(0.34, 0.84, 0.32, 0.048, "今天要去东京站"),
    ],
    [
      obs(0.30, 0.78, 0.40, 0.048, "とても楽しみにしています"),
      obs(0.35, 0.84, 0.30, 0.048, "非常期待"),
    ],
    [
      obs(0.30, 0.72, 0.40, 0.048, "一緒に公園へ行きましょう"),
      obs(0.28, 0.78, 0.44, 0.048, "我们吃完午饭以后一起"),
      obs(0.32, 0.84, 0.36, 0.048, "去附近的公园散步吧"),
    ],
  ]

  let jpOnly = SubtitleDetector.detect(frames: jpTopShiftingFrames, options: SubtitleDetectionOptions(maskLanguage: .japanese))
  #expect(jpOnly?.matchedMaskLanguage == true)
  #expect((jpOnly?.area.y ?? 1) <= 0.72)
  #expect(((jpOnly?.area.y ?? 0) + (jpOnly?.area.height ?? 0)) >= 0.828)
  #expect(((jpOnly?.area.y ?? 0) + (jpOnly?.area.height ?? 0)) <= 0.836)

  let cnFromJpShift = SubtitleDetector.detect(frames: jpTopShiftingFrames, options: SubtitleDetectionOptions(maskLanguage: .chinese))
  #expect(cnFromJpShift?.matchedMaskLanguage == true)
  #expect((cnFromJpShift?.area.y ?? 0) >= 0.772)
  #expect((cnFromJpShift?.area.y ?? 1) <= 0.78)
  #expect(((cnFromJpShift?.area.y ?? 0) + (cnFromJpShift?.area.height ?? 0)) >= 0.888)
}

@Test func sandwichedPreservedOrNeutralLineNeverChopsOffTargetSubtitleLines() {
  // P1 #2 regression (a): Two-speaker interleaved bilingual dialogue in one contiguous group: CN1 / EN1 / CN2 / EN2.
  let interleavedFrames: [[OCRTextBox]] = [
    [
      obs(0.30, 0.64, 0.40, 0.048, "第一句说话人中文"),
      obs(0.28, 0.70, 0.44, 0.044, "First speaker English line"),
      obs(0.30, 0.76, 0.40, 0.048, "第二句说话人中文"),
      obs(0.28, 0.82, 0.44, 0.044, "Second speaker English line"),
    ],
    [
      obs(0.32, 0.64, 0.36, 0.048, "你好欢迎来到这里"),
      obs(0.28, 0.70, 0.44, 0.044, "Hello and welcome here"),
      obs(0.32, 0.76, 0.36, 0.048, "很高兴见到你"),
      obs(0.30, 0.82, 0.40, 0.044, "Nice to meet you"),
    ],
  ]

  let cnMask = SubtitleDetector.detect(frames: interleavedFrames, options: SubtitleDetectionOptions(maskLanguage: .chinese))
  #expect(cnMask != nil)
  if let cnMask {
    #expect(cnMask.matchedMaskLanguage)
    #expect(cnMask.lines.count == 4)
    // Must cover BOTH CN1 (0.64...0.688) and CN2 (0.76...0.808), while stopping above EN2 (0.82).
    #expect(cnMask.area.y <= 0.64)
    #expect(cnMask.area.y + cnMask.area.height >= 0.808)
    #expect(cnMask.area.y + cnMask.area.height <= 0.816)
  }

  let enMask = SubtitleDetector.detect(frames: interleavedFrames, options: SubtitleDetectionOptions(maskLanguage: .english))
  #expect(enMask != nil)
  if let enMask {
    #expect(enMask.matchedMaskLanguage)
    #expect(enMask.lines.count == 4)
    // Must cover BOTH EN1 (0.70...0.744) and EN2 (0.82...0.864), while stopping below CN1 (0.688).
    #expect(enMask.area.y >= 0.692)
    #expect(enMask.area.y <= 0.70)
    #expect(enMask.area.y + enMask.area.height >= 0.864)
  }

  // P1 #2 regression (b): Monolingual Chinese with a numeric/neutral (`.other`) line sandwiched in the middle.
  let numericMiddleFrames: [[OCRTextBox]] = [
    [
      obs(0.32, 0.720, 0.36, 0.048, "第一行中文字幕"),
      obs(0.42, 0.775, 0.16, 0.042, "2026 - 12"),
      obs(0.32, 0.825, 0.36, 0.048, "第二行中文字幕"),
    ],
    [
      obs(0.32, 0.720, 0.36, 0.048, "下一句第一行中文"),
      obs(0.42, 0.775, 0.16, 0.042, "100 / 200"),
      obs(0.32, 0.825, 0.36, 0.048, "下一句第二行中文"),
    ],
  ]

  let cnWithNumericMiddle = SubtitleDetector.detect(
    frames: numericMiddleFrames, options: SubtitleDetectionOptions(maskLanguage: .chinese))
  #expect(cnWithNumericMiddle != nil)
  if let cnWithNumericMiddle {
    #expect(cnWithNumericMiddle.matchedMaskLanguage)
    // Neither line 1 (0.720...0.768) nor line 2 (0.825...0.873) may be chopped off by the neutral middle row.
    #expect(cnWithNumericMiddle.area.y < 0.720)
    #expect(cnWithNumericMiddle.area.y + cnWithNumericMiddle.area.height > 0.873)
  }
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
