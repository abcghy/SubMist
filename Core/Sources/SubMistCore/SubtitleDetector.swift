/// Rough script classification for a recognised subtitle line, kept ready for bilingual filtering (#15).
public enum SubtitleLanguage: String, Codable, Equatable, Hashable, Sendable {
  case chinese = "zh"
  case japanese = "ja"
  case other = "other"

  /// Classifies a recognised text line using the M2 heuristic:
  /// kana indicates Japanese, dominant Han characters indicate Chinese, otherwise other (e.g. English/Latin).
  public static func detect(in text: String) -> SubtitleLanguage {
    let letters = text.unicodeScalars.filter { $0.properties.isAlphabetic }
    guard !letters.isEmpty else { return .other }
    let kana = letters.filter { (0x3040...0x30FF).contains($0.value) }.count
    let han = letters.filter { (0x4E00...0x9FFF).contains($0.value) }.count
    if kana > 0 && (kana + han) * 2 > letters.count { return .japanese }
    return han * 3 > letters.count ? .chinese : .other
  }
}

/// One text box recognised in a single video frame, in normalised window coordinates (origin at top-left, 0...1).
/// Recognised text is transient and used only in memory for cross-frame comparison.
public struct OCRTextBox: Equatable, Sendable {
  public var box: RelativeArea
  public var text: String
  public var confidence: Double
  public var language: SubtitleLanguage

  public init(box: RelativeArea, text: String, confidence: Double = 1.0, language: SubtitleLanguage? = nil) {
    self.box = box
    self.text = text
    self.confidence = confidence
    self.language = language ?? SubtitleLanguage.detect(in: text)
  }
}

/// How to handle a candidate whose text never changed across the multi-frame sampling window.
/// This happens both for paused/slow subtitles and for static news banners or title bars.
public enum StaticCandidatePolicy: String, Codable, Equatable, Hashable, Sendable {
  /// Move the blur to the candidate and open adjust mode so the user can confirm or discard it.
  case confirmInAdjustMode
  /// Apply the blur directly without entering adjust mode.
  case applyDirectly
  /// Treat static-only candidates as not found.
  case rejectAsNotFound
}

/// Tuning knobs for `SubtitleDetector`. Defaults follow the M2 empirical findings.
public struct SubtitleDetectionOptions: Equatable, Sendable {
  /// Width-to-height ratio of the player window, used to judge horizontal gaps between pieces of one line.
  public var aspectRatio: Double
  /// Exclude rows whose words slide horizontally across frames (danmaku, scrolling tickers).
  public var dropMoving: Bool
  /// Policy when the winning group's text did not change over `minimumFramesForStaticCheck` or more frames.
  public var staticPolicy: StaticCandidatePolicy
  /// Fewest sampled frames required before declaring a candidate static.
  public var minimumFramesForStaticCheck: Int
  /// Fewest sampled frames required before allowing early stop on a high-confidence changing subtitle.
  public var earlyStopFrameCount: Int

  public init(
    aspectRatio: Double = 16.0 / 9.0,
    dropMoving: Bool = true,
    staticPolicy: StaticCandidatePolicy = .confirmInAdjustMode,
    minimumFramesForStaticCheck: Int = 3,
    earlyStopFrameCount: Int = 3
  ) {
    self.aspectRatio = max(0.25, aspectRatio)
    self.dropMoving = dropMoving
    self.staticPolicy = staticPolicy
    self.minimumFramesForStaticCheck = max(1, minimumFramesForStaticCheck)
    self.earlyStopFrameCount = max(2, earlyStopFrameCount)
  }
}

/// One horizontal line band inside the detected subtitle region, carrying its dominant language for #15.
public struct SubtitleLineCluster: Equatable, Sendable {
  public var box: RelativeArea
  public var lineHeight: Double
  public var frameCount: Int
  public var distinctTextCount: Int
  public var dominantLanguage: SubtitleLanguage

  public init(
    box: RelativeArea, lineHeight: Double, frameCount: Int, distinctTextCount: Int, dominantLanguage: SubtitleLanguage
  ) {
    self.box = box
    self.lineHeight = lineHeight
    self.frameCount = frameCount
    self.distinctTextCount = distinctTextCount
    self.dominantLanguage = dominantLanguage
  }
}

/// Output of `SubtitleDetector.detect(frames:playerSize:options:)`.
public struct SubtitleDetectionResult: Equatable, Sendable {
  /// Padded subtitle region in normalised window coordinates (0...1), ready to apply as an `AppBlur` area.
  public var area: RelativeArea
  /// Unpadded union of the winning subtitle lines in normalised window coordinates.
  public var rawBox: RelativeArea
  /// Constituent horizontal lines sorted top to bottom (prepared for #15 bilingual splitting).
  public var lines: [SubtitleLineCluster]
  /// Whether at least one line in the winning group changed its wording across the sampled frames.
  public var hasTextChanged: Bool
  /// True when the candidate was static across enough frames and `staticPolicy == .confirmInAdjustMode`.
  public var needsConfirmation: Bool
  /// Number of distinct frames in which the winning group appeared.
  public var observedFrameCount: Int

  public init(
    area: RelativeArea,
    rawBox: RelativeArea,
    lines: [SubtitleLineCluster],
    hasTextChanged: Bool,
    needsConfirmation: Bool,
    observedFrameCount: Int
  ) {
    self.area = area
    self.rawBox = rawBox
    self.lines = lines
    self.hasTextChanged = hasTextChanged
    self.needsConfirmation = needsConfirmation
    self.observedFrameCount = observedFrameCount
  }
}

/// Pure multi-frame subtitle localiser distilled from the M2 experiment (`Experiments/M2/Sources/Lib/Rules.swift`).
/// Coordinates are normalised (0...1) with origin at the top-left of the player window.
public enum SubtitleDetector {
  /// Default multi-frame capture plan: 5 frames taken 1 second apart (M2 recommendation).
  public static let defaultFrameCount = 5
  public static let defaultFrameInterval = 1.0

  /// Converts a Vision normalised bounding box (origin at bottom-left) into a Core `RelativeArea` (origin at top-left).
  public static func areaFromVisionBoundingBox(x: Double, y: Double, width: Double, height: Double) -> RelativeArea {
    let clampedX = max(0.0, min(1.0, x))
    let clampedTop = max(0.0, min(1.0, 1.0 - (y + height)))
    let clampedW = max(0.0, min(1.0 - clampedX, width))
    let clampedH = max(0.0, min(1.0 - clampedTop, height))
    return RelativeArea(x: clampedX, y: clampedTop, width: clampedW, height: clampedH)
  }

  /// Joins fragments that Vision split on wide spaces or full-width punctuation into single lines.
  public static func joined(_ observations: [OCRTextBox], aspectRatio: Double = 16.0 / 9.0) -> [OCRTextBox] {
    let ratio = max(0.25, aspectRatio)
    var lines: [OCRTextBox] = []
    for obs in observations.sorted(by: { $0.box.x < $1.box.x }) {
      let b = obs.box
      if let i = lines.firstIndex(where: { existing in
        let a = existing.box
        let shared = min(a.maxY, b.maxY) - max(a.y, b.y)
        guard a.height > 0, b.height > 0 else { return false }
        return shared > 0.6 * min(a.height, b.height)
          && (0.65...1.55).contains(b.height / a.height)
          && (b.x - a.maxX) * ratio < 1.2 * max(a.height, b.height)
      }) {
        let mergedText = lines[i].text + " " + obs.text
        lines[i] = OCRTextBox(
          box: lines[i].box.union(b),
          text: mergedText,
          confidence: min(lines[i].confidence, obs.confidence)
        )
      } else {
        lines.append(obs)
      }
    }
    return lines
  }

  /// Whether a single joined line could plausibly be a subtitle rather than page UI, controls, or corner logos.
  public static func isPlausible(_ observation: OCRTextBox) -> Bool {
    let b = observation.box
    // Smaller is page text or player controls. Two large lines are sometimes merged into one box.
    guard b.height >= 0.025 && b.height <= 0.20 else { return false }
    // Subtitles reach into the middle fifth, even when left-aligned or slightly off-centre.
    guard b.x < 0.60 && b.maxX > 0.40 else { return false }
    // At least two non-whitespace characters.
    return observation.text.filter { !$0.isWhitespace }.count >= 2
  }

  /// Whether two readings represent the same words, allowing up to 25% edit distance for OCR jitter.
  public static func areTextsSimilar(_ a: String, _ b: String) -> Bool {
    let x = Array(a.lowercased().filter { !$0.isWhitespace })
    let y = Array(b.lowercased().filter { !$0.isWhitespace })
    let longest = max(x.count, y.count)
    if longest == 0 { return true }
    if abs(x.count - y.count) * 4 > longest { return false }
    var row = Array(0...y.count)
    for i in x.indices {
      var previous = row[0]
      row[0] = i + 1
      for j in y.indices {
        let cost = min(row[j] + 1, row[j + 1] + 1, previous + (x[i] == y[j] ? 0 : 1))
        previous = row[j + 1]
        row[j + 1] = cost
      }
    }
    return row[y.count] * 4 <= longest
  }

  /// Aggregates multi-frame OCR observations into the best subtitle region, or nil when nothing looks like subtitles.
  public static func detect(
    frames: [[OCRTextBox]],
    playerSize: Size? = nil,
    options: SubtitleDetectionOptions = SubtitleDetectionOptions()
  ) -> SubtitleDetectionResult? {
    guard !frames.isEmpty else { return nil }

    let ratio = playerSize.map { $0.height > 0 ? $0.width / $0.height : options.aspectRatio } ?? options.aspectRatio
    let candidates = frames.map { joined($0, aspectRatio: ratio).filter(isPlausible) }
    var rows = buildRows(candidates)
    if options.dropMoving {
      rows = rows.filter { !isMoving($0) }
    }
    guard !rows.isEmpty else { return nil }

    // Group vertically adjacent rows so bilingual or two-line wrapped subtitles stay together.
    var groups: [[Row]] = []
    for row in rows.sorted(by: { $0.midY < $1.midY }) {
      if let last = groups.last?.last, row.box.y - last.box.maxY < 0.8 * max(row.height, last.height) {
        groups[groups.count - 1].append(row)
      } else {
        groups.append([row])
      }
    }

    func weight(_ group: [Row]) -> (score: Double, midY: Double) {
      let items = group.flatMap(\.items)
      let seen = Double(Set(items.map(\.frame)).count)
      let changes = Double(group.map(\.distinctTextCount).max() ?? 1)
      let midY = median(items.map { $0.observation.box.midY })
      let low = midY > 0.55 ? 2.0 : 1.0
      return (seen * (1.0 + 0.5 * min(changes - 1.0, 3.0)) * low, midY)
    }

    let hasEnoughFramesForStatic = frames.count >= options.minimumFramesForStaticCheck
    if options.staticPolicy == .rejectAsNotFound && hasEnoughFramesForStatic {
      groups = groups.filter { group in group.contains { $0.distinctTextCount >= 2 } }
    }

    guard
      let best = groups.max(by: { a, b in
        let wa = weight(a)
        let wb = weight(b)
        if wa.score != wb.score { return wa.score < wb.score }
        return wa.midY < wb.midY
      })
    else { return nil }

    let rawBox = best.dropFirst().reduce(best[0].box) { $0.union($1.box) }
    let lineHeight = median(best.map(\.height))
    let area = padded(box: rawBox, lineHeight: lineHeight, playerSize: playerSize)
    let lines = best.map { row in
      SubtitleLineCluster(
        box: row.box,
        lineHeight: row.height,
        frameCount: row.frameCount,
        distinctTextCount: row.distinctTextCount,
        dominantLanguage: row.dominantLanguage
      )
    }
    let hasTextChanged = best.contains { $0.distinctTextCount >= 2 }
    let observedFrameCount = Set(best.flatMap(\.items).map(\.frame)).count
    let needsConfirmation = hasEnoughFramesForStatic && !hasTextChanged && options.staticPolicy == .confirmInAdjustMode

    return SubtitleDetectionResult(
      area: area,
      rawBox: rawBox,
      lines: lines,
      hasTextChanged: hasTextChanged,
      needsConfirmation: needsConfirmation,
      observedFrameCount: observedFrameCount
    )
  }

  /// Returns true when the frames gathered so far already show a high-confidence changing subtitle in the lower region,
  /// allowing capture to finish early for snappier responsiveness.
  public static func shouldStopEarly(
    frames: [[OCRTextBox]],
    playerSize: Size? = nil,
    options: SubtitleDetectionOptions = SubtitleDetectionOptions()
  ) -> Bool {
    guard frames.count >= options.earlyStopFrameCount else { return false }
    guard let result = detect(frames: frames, playerSize: playerSize, options: options) else { return false }
    return result.hasTextChanged
      && result.observedFrameCount >= options.earlyStopFrameCount
      && result.rawBox.midY > 0.55
  }

  /// Pads a detected subtitle box for shorter/longer future lines while staying within the player window (0...1).
  /// Mirrors horizontally around the window centre (at least 60% wide, 1.25x furthest edge, capped at 96% wide),
  /// adds a quarter line height above and below, and respects the blur bar's minimum point size when `playerSize` is known.
  public static func padded(box: RelativeArea, lineHeight: Double, playerSize: Size? = nil) -> RelativeArea {
    let half = min(0.48, max(0.30, 1.25 * max(0.5 - box.x, box.maxX - 0.5)))
    let extra = 0.25 * lineHeight
    var x0 = 0.5 - half
    var x1 = 0.5 + half
    var y0 = max(0.0, box.y - extra)
    var y1 = min(1.0, box.maxY + extra)

    if let size = playerSize, size.width > 0, size.height > 0 {
      let minRelW = min(1.0, Rect.minimumAreaWidth / size.width)
      let minRelH = min(1.0, Rect.minimumAreaHeight / size.height)
      if x1 - x0 < minRelW {
        let midX = (x0 + x1) / 2
        x0 = max(0.0, min(1.0 - minRelW, midX - minRelW / 2))
        x1 = x0 + minRelW
      }
      if y1 - y0 < minRelH {
        let midY = (y0 + y1) / 2
        y0 = max(0.0, min(1.0 - minRelH, midY - minRelH / 2))
        y1 = y0 + minRelH
      }
    }

    return RelativeArea(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
  }

  // MARK: - Internals

  private struct Row {
    var items: [(frame: Int, observation: OCRTextBox)]

    var box: RelativeArea {
      items.dropFirst().reduce(items[0].observation.box) { $0.union($1.observation.box) }
    }

    var midY: Double { SubtitleDetector.median(items.map { $0.observation.box.midY }) }
    var height: Double { SubtitleDetector.median(items.map { $0.observation.box.height }) }
    var frameCount: Int { Set(items.map(\.frame)).count }

    var distinctTextCount: Int {
      var seen: [String] = []
      for item in items where !seen.contains(where: { SubtitleDetector.areTextsSimilar($0, item.observation.text) }) {
        seen.append(item.observation.text)
      }
      return seen.count
    }

    var dominantLanguage: SubtitleLanguage {
      var counts: [SubtitleLanguage: Int] = [:]
      for item in items { counts[item.observation.language, default: 0] += 1 }
      return counts.max { a, b in
        if a.value != b.value { return a.value < b.value }
        return a.key.rawValue > b.key.rawValue
      }?.key ?? .other
    }
  }

  private static func buildRows(_ frames: [[OCRTextBox]]) -> [Row] {
    var rows: [Row] = []
    let items = frames.enumerated().flatMap { frame in
      frame.element.map { (frame: frame.offset, observation: $0) }
    }
    for item in items.sorted(by: { $0.observation.box.midY < $1.observation.box.midY }) {
      let b = item.observation.box
      if let i = rows.firstIndex(where: { row in
        guard row.height > 0, b.height > 0 else { return false }
        return abs(row.midY - b.midY) < 0.5 * max(row.height, b.height)
          && (0.60...1.70).contains(b.height / row.height)
      }) {
        rows[i].items.append(item)
      } else {
        rows.append(Row(items: [item]))
      }
    }
    return rows
  }

  /// Same words shifting horizontally across frames indicate bullet comments (danmaku) or news tickers.
  private static func isMoving(_ row: Row) -> Bool {
    row.items.contains { a in
      let compactLen = a.observation.text.filter { !$0.isWhitespace }.count
      guard compactLen >= 2 else { return false }
      let moveThreshold = compactLen >= 3 ? 0.03 : 0.06
      return row.items.contains { b in
        a.frame < b.frame
          && areTextsSimilar(a.observation.text, b.observation.text)
          && abs(a.observation.box.midX - b.observation.box.midX) > moveThreshold
      }
    }
  }

  private static func median(_ values: [Double]) -> Double {
    let sorted = values.sorted()
    guard !sorted.isEmpty else { return 0 }
    return (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
  }
}

extension RelativeArea {
  var maxX: Double { x + width }
  var maxY: Double { y + height }
  var midX: Double { x + width / 2 }
  var midY: Double { y + height / 2 }

  func union(_ other: RelativeArea) -> RelativeArea {
    let x0 = min(x, other.x)
    let y0 = min(y, other.y)
    let x1 = max(maxX, other.maxX)
    let y1 = max(maxY, other.maxY)
    return RelativeArea(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
  }
}
