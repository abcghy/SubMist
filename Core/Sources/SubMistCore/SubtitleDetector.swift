/// Script classification for a recognised subtitle line, used for bilingual language filtering (#15).
public enum SubtitleLanguage: String, Codable, Equatable, Hashable, Sendable {
  case chinese = "zh"
  case english = "en"
  case japanese = "ja"
  case other = "other"

  /// Classifies a recognised text line using the M2 script heuristic refined for bilingual masking:
  /// kana indicates Japanese, substantial Han characters indicate Chinese (even with numbers, punctuation,
  /// or occasional English proper nouns), dominant Latin letters indicate English, and other scripts fall back to `.other`.
  public static func detect(in text: String) -> SubtitleLanguage {
    let letters = text.unicodeScalars.filter { $0.properties.isAlphabetic }
    guard !letters.isEmpty else { return .other }
    let kana = letters.filter { isKana($0) }.count
    let han = letters.filter { isHan($0) }.count
    let latin = letters.filter { isLatin($0) }.count

    if kana > 0 && (kana + han) * 3 >= letters.count { return .japanese }
    if han > 0 && han * 4 >= letters.count { return .chinese }
    if latin * 2 > letters.count { return .english }
    return .other
  }

  private static func isKana(_ scalar: Unicode.Scalar) -> Bool {
    let v = scalar.value
    // Excludes U+30FC (prolonged sound mark) and U+30FB so OCR noise on Chinese `一` never triggers Japanese.
    return (0x3041...0x3096).contains(v)
      || (0x30A1...0x30FA).contains(v)
      || (0x31F0...0x31FF).contains(v)
      || (0xFF66...0xFF9D).contains(v)
  }

  private static func isHan(_ scalar: Unicode.Scalar) -> Bool {
    let v = scalar.value
    return (0x4E00...0x9FFF).contains(v)
      || (0x3400...0x4DBF).contains(v)
      || (0xF900...0xFAFF).contains(v)
  }

  private static func isLatin(_ scalar: Unicode.Scalar) -> Bool {
    let v = scalar.value
    return (0x0041...0x005A).contains(v)
      || (0x0061...0x007A).contains(v)
      || (0x00C0...0x024F).contains(v)
      || (0x1E00...0x1EFF).contains(v)
      || (0xFF21...0xFF3A).contains(v)
      || (0xFF41...0xFF5A).contains(v)
  }
}

/// Which subtitle language(s) OCR detection should cover when bilingual or multilingual subtitles appear.
public enum SubtitleMaskLanguage: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
  case all = "all"
  case chinese = "zh"
  case english = "en"
  case japanese = "ja"

  /// Whether a detected subtitle line classified as `language` should be masked under this preference.
  public func matches(_ language: SubtitleLanguage) -> Bool {
    switch self {
    case .all: true
    case .chinese: language == .chinese
    case .english: language == .english
    case .japanese: language == .japanese
    }
  }
}

/// Outcome of applying a `SubtitleMaskLanguage` to the horizontal line clusters of a detected subtitle group.
public enum SubtitleMaskSelection: Equatable, Sendable {
  /// One or more lines matched the chosen language; `area` is padded without encroaching on preserved lines.
  case matched(area: RelativeArea, rawBox: RelativeArea, matchedLines: [SubtitleLineCluster])
  /// Subtitles were detected, but none belonged to the chosen language.
  case languageNotFound(availableLanguages: [SubtitleLanguage])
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
  /// Which language(s) to mask when bilingual subtitles are detected. Defaults to `.all`.
  public var maskLanguage: SubtitleMaskLanguage

  public init(
    aspectRatio: Double = 16.0 / 9.0,
    dropMoving: Bool = true,
    staticPolicy: StaticCandidatePolicy = .confirmInAdjustMode,
    minimumFramesForStaticCheck: Int = 3,
    earlyStopFrameCount: Int = 3,
    maskLanguage: SubtitleMaskLanguage = .all
  ) {
    self.aspectRatio = max(0.25, aspectRatio)
    self.dropMoving = dropMoving
    self.staticPolicy = staticPolicy
    self.minimumFramesForStaticCheck = max(1, minimumFramesForStaticCheck)
    self.earlyStopFrameCount = max(2, earlyStopFrameCount)
    self.maskLanguage = maskLanguage
  }
}

/// One horizontal line band inside the detected subtitle region, carrying its language tags for #15.
public struct SubtitleLineCluster: Equatable, Sendable {
  public var box: RelativeArea
  public var lineHeight: Double
  public var frameCount: Int
  public var distinctTextCount: Int
  public var dominantLanguage: SubtitleLanguage
  /// All concrete languages observed in this vertical band across sampled frames (never stores text).
  /// When subtitle line counts shift across frames (e.g. a wrapped second line pushes the top language up),
  /// a single band can hold two different languages on different frames; masking prefers covering the target.
  public var observedLanguages: Set<SubtitleLanguage>

  public init(
    box: RelativeArea,
    lineHeight: Double,
    frameCount: Int,
    distinctTextCount: Int,
    dominantLanguage: SubtitleLanguage,
    observedLanguages: Set<SubtitleLanguage>? = nil
  ) {
    self.box = box
    self.lineHeight = lineHeight
    self.frameCount = frameCount
    self.distinctTextCount = distinctTextCount
    self.dominantLanguage = dominantLanguage
    self.observedLanguages = observedLanguages ?? [dominantLanguage]
  }

  /// Whether this line band should be masked under `maskLanguage`.
  public func matches(_ maskLanguage: SubtitleMaskLanguage) -> Bool {
    if maskLanguage == .all { return true }
    return observedLanguages.contains { maskLanguage.matches($0) }
  }
}

/// Output of `SubtitleDetector.detect(frames:playerSize:options:)`.
public struct SubtitleDetectionResult: Equatable, Sendable {
  /// Padded subtitle region in normalised window coordinates (0...1).
  /// When `matchedMaskLanguage` is true, covers only the lines matching `maskLanguage` without encroaching on preserved lines.
  public var area: RelativeArea
  /// Unpadded union of the masked lines (or all lines when `matchedMaskLanguage` is false) in normalised window coordinates.
  public var rawBox: RelativeArea
  /// All constituent horizontal lines of the detected subtitle group sorted top to bottom (geometry and language tag only, never text).
  public var lines: [SubtitleLineCluster]
  /// Whether at least one line in the winning group changed its wording across the sampled frames.
  public var hasTextChanged: Bool
  /// True when the candidate was static across enough frames and `staticPolicy == .confirmInAdjustMode`.
  public var needsConfirmation: Bool
  /// Number of distinct frames in which the winning group appeared.
  public var observedFrameCount: Int
  /// The mask language preference that was applied to produce `area`.
  public var maskLanguage: SubtitleMaskLanguage
  /// False when subtitles were detected, but none of the detected lines matched `maskLanguage`.
  public var matchedMaskLanguage: Bool
  /// The subset of `lines` matched by `maskLanguage` (empty when `matchedMaskLanguage` is false).
  public var matchedLines: [SubtitleLineCluster]
  /// Distinct languages present in `lines`, ordered top to bottom.
  public var availableLanguages: [SubtitleLanguage]

  /// The padded area to apply when `maskLanguage` matched at least one line, or `nil` when only other languages were present.
  public var maskedArea: RelativeArea? {
    matchedMaskLanguage ? area : nil
  }

  /// Recomputes the masked area for a different `maskLanguage` directly from the geometry-only `lines`.
  public func selection(for maskLanguage: SubtitleMaskLanguage, playerSize: Size? = nil) -> SubtitleMaskSelection {
    SubtitleDetector.selectMask(for: maskLanguage, in: lines, playerSize: playerSize)
  }

  public init(
    area: RelativeArea,
    rawBox: RelativeArea,
    lines: [SubtitleLineCluster],
    hasTextChanged: Bool,
    needsConfirmation: Bool,
    observedFrameCount: Int,
    maskLanguage: SubtitleMaskLanguage = .all,
    matchedMaskLanguage: Bool = true,
    matchedLines: [SubtitleLineCluster]? = nil,
    availableLanguages: [SubtitleLanguage]? = nil
  ) {
    self.area = area
    self.rawBox = rawBox
    self.lines = lines
    self.hasTextChanged = hasTextChanged
    self.needsConfirmation = needsConfirmation
    self.observedFrameCount = observedFrameCount
    self.maskLanguage = maskLanguage
    self.matchedMaskLanguage = matchedMaskLanguage
    self.matchedLines = matchedLines ?? (matchedMaskLanguage ? lines : [])
    self.availableLanguages = availableLanguages ?? SubtitleDetector.orderedLanguages(in: lines)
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

    let allRawBox = best.dropFirst().reduce(best[0].box) { $0.union($1.box) }
    let allLineHeight = median(best.map(\.height))
    let lines = best.enumerated().map { index, row in
      let dominant = row.dominantLanguage
      let observed = observedLanguages(forRowAt: index, in: best, dominant: dominant)
      return SubtitleLineCluster(
        box: row.box,
        lineHeight: row.height,
        frameCount: row.frameCount,
        distinctTextCount: row.distinctTextCount,
        dominantLanguage: dominant,
        observedLanguages: observed
      )
    }
    let hasTextChanged = best.contains { $0.distinctTextCount >= 2 }
    let observedFrameCount = Set(best.flatMap(\.items).map(\.frame)).count
    let needsConfirmation = hasEnoughFramesForStatic && !hasTextChanged && options.staticPolicy == .confirmInAdjustMode
    let availableLanguages = orderedLanguages(in: lines)

    switch selectMask(for: options.maskLanguage, in: lines, playerSize: playerSize) {
    case .matched(let area, let rawBox, let matchedLines):
      return SubtitleDetectionResult(
        area: area,
        rawBox: rawBox,
        lines: lines,
        hasTextChanged: hasTextChanged,
        needsConfirmation: needsConfirmation,
        observedFrameCount: observedFrameCount,
        maskLanguage: options.maskLanguage,
        matchedMaskLanguage: true,
        matchedLines: matchedLines,
        availableLanguages: availableLanguages
      )
    case .languageNotFound:
      let fallbackArea = padded(box: allRawBox, lineHeight: allLineHeight, playerSize: playerSize)
      return SubtitleDetectionResult(
        area: fallbackArea,
        rawBox: allRawBox,
        lines: lines,
        hasTextChanged: hasTextChanged,
        needsConfirmation: needsConfirmation,
        observedFrameCount: observedFrameCount,
        maskLanguage: options.maskLanguage,
        matchedMaskLanguage: false,
        matchedLines: [],
        availableLanguages: availableLanguages
      )
    }
  }

  /// Resolves which area to blur for `maskLanguage` from already-clustered horizontal subtitle lines.
  /// When masking only one language of a bilingual subtitle, vertical padding is clamped at the midpoint between
  /// the masked band and any adjacent preserved line so the preserved language stays completely clear.
  public static func selectMask(
    for maskLanguage: SubtitleMaskLanguage,
    in lines: [SubtitleLineCluster],
    playerSize: Size? = nil
  ) -> SubtitleMaskSelection {
    guard !lines.isEmpty else { return .languageNotFound(availableLanguages: []) }
    let ordered = lines.sorted { $0.box.midY < $1.box.midY }
    let available = orderedLanguages(in: ordered)

    if maskLanguage == .all {
      let rawBox = ordered.dropFirst().reduce(ordered[0].box) { $0.union($1.box) }
      let lineHeight = median(ordered.map(\.lineHeight))
      let area = padded(box: rawBox, lineHeight: lineHeight, playerSize: playerSize)
      return .matched(area: area, rawBox: rawBox, matchedLines: ordered)
    }

    let matched = ordered.filter { $0.matches(maskLanguage) }
    guard !matched.isEmpty else {
      return .languageNotFound(availableLanguages: available)
    }
    let preserved = ordered.filter { !$0.matches(maskLanguage) }
    let rawBox = matched.dropFirst().reduce(matched[0].box) { $0.union($1.box) }
    let lineHeight = median(matched.map(\.lineHeight))

    // Only clamp vertical padding against preserved lines strictly outside `rawBox`.
    // A preserved or neutral line sandwiched between two target lines sits inside `rawBox` and must never chop off a target line.
    var minYLimit = 0.0
    var maxYLimit = 1.0
    if let lowestAbove = preserved.filter({ $0.box.midY < rawBox.y }).max(by: { $0.box.maxY < $1.box.maxY }) {
      let midpoint = (lowestAbove.box.maxY + rawBox.y) / 2
      if lowestAbove.box.maxY <= rawBox.y {
        minYLimit = max(0.0, midpoint)
      } else {
        let firstMatched = matched[0].box
        minYLimit = max(0.0, min(firstMatched.y + firstMatched.height * 0.25, midpoint))
      }
    }
    if let highestBelow = preserved.filter({ $0.box.midY > rawBox.maxY }).min(by: { $0.box.y < $1.box.y }) {
      let midpoint = (rawBox.maxY + highestBelow.box.y) / 2
      if highestBelow.box.y >= rawBox.maxY {
        maxYLimit = min(1.0, midpoint)
      } else {
        let lastMatched = matched[matched.count - 1].box
        maxYLimit = min(1.0, max(lastMatched.maxY - lastMatched.height * 0.25, midpoint))
      }
    }

    let area = padded(box: rawBox, lineHeight: lineHeight, playerSize: playerSize, minY: minYLimit, maxY: maxYLimit)
    return .matched(area: area, rawBox: rawBox, matchedLines: matched)
  }

  /// Returns true when the frames gathered so far already show a high-confidence changing subtitle in the lower region,
  /// allowing capture to finish early for snappier responsiveness.
  /// When a specific `maskLanguage` is requested, keeps sampling if that language has not appeared yet.
  public static func shouldStopEarly(
    frames: [[OCRTextBox]],
    playerSize: Size? = nil,
    options: SubtitleDetectionOptions = SubtitleDetectionOptions()
  ) -> Bool {
    guard frames.count >= options.earlyStopFrameCount else { return false }
    guard let result = detect(frames: frames, playerSize: playerSize, options: options) else { return false }
    return result.hasTextChanged
      && result.matchedMaskLanguage
      && result.observedFrameCount >= options.earlyStopFrameCount
      && result.rawBox.midY > 0.55
  }

  /// Pads a detected subtitle box for shorter/longer future lines while staying within `[minY, maxY]` and `[0, 1]`.
  /// Mirrors horizontally around the window centre (at least 60% wide, 1.25x furthest edge, capped at 96% wide),
  /// adds a quarter line height above and below, and expands toward the unconstrained side when enforcing the
  /// blur bar's minimum point height so adjacent preserved bilingual lines are never covered.
  public static func padded(
    box: RelativeArea,
    lineHeight: Double,
    playerSize: Size? = nil,
    minY: Double = 0.0,
    maxY: Double = 1.0
  ) -> RelativeArea {
    let safeMinY = max(0.0, min(1.0, minY))
    let safeMaxY = max(safeMinY, min(1.0, maxY))
    let half = min(0.48, max(0.30, 1.25 * max(0.5 - box.x, box.maxX - 0.5)))
    let extra = 0.25 * lineHeight
    var x0 = 0.5 - half
    var x1 = 0.5 + half
    var y0 = max(safeMinY, box.y - extra)
    var y1 = min(safeMaxY, box.maxY + extra)
    if y1 < y0 {
      let mid = (safeMinY + safeMaxY) / 2
      y0 = mid
      y1 = mid
    }

    if let size = playerSize, size.width > 0, size.height > 0 {
      let minRelW = min(1.0, Rect.minimumAreaWidth / size.width)
      let minRelH = min(1.0, Rect.minimumAreaHeight / size.height)
      if x1 - x0 < minRelW {
        let midX = (x0 + x1) / 2
        x0 = max(0.0, min(1.0 - minRelW, midX - minRelW / 2))
        x1 = x0 + minRelW
      }
      if y1 - y0 < minRelH {
        let availableH = safeMaxY - safeMinY
        let targetH = min(minRelH, availableH)
        let topConstrained = safeMinY > 0.0
        let bottomConstrained = safeMaxY < 1.0
        if topConstrained && !bottomConstrained {
          y1 = min(safeMaxY, y0 + targetH)
          y0 = max(safeMinY, y1 - targetH)
        } else if bottomConstrained && !topConstrained {
          y0 = max(safeMinY, y1 - targetH)
          y1 = min(safeMaxY, y0 + targetH)
        } else {
          let midY = (y0 + y1) / 2
          y0 = max(safeMinY, min(safeMaxY - targetH, midY - targetH / 2))
          y1 = min(safeMaxY, y0 + targetH)
        }
      }
    }

    return RelativeArea(x: x0, y: y0, width: x1 - x0, height: max(0.001, y1 - y0))
  }

  // MARK: - Internals

  static func orderedLanguages(in lines: [SubtitleLineCluster]) -> [SubtitleLanguage] {
    var result: [SubtitleLanguage] = []
    let tieOrder: [SubtitleLanguage] = [.chinese, .english, .japanese, .other]
    for line in lines {
      if !result.contains(line.dominantLanguage) {
        result.append(line.dominantLanguage)
      }
      for lang in tieOrder where line.observedLanguages.contains(lang) && !result.contains(lang) {
        result.append(lang)
      }
    }
    return result
  }

  /// Collects every concrete language genuinely seen in `group[rowIndex]`.
  /// An all-Kanji observation on a Japanese-dominant row is treated as Japanese when no other row in that same frame
  /// carries Japanese, preventing all-Kanji Japanese phrases from pulling the row into Chinese-only masks.
  private static func observedLanguages(
    forRowAt rowIndex: Int, in group: [Row], dominant: SubtitleLanguage
  ) -> Set<SubtitleLanguage> {
    let row = group[rowIndex]
    var observed: Set<SubtitleLanguage> = []
    for item in row.items {
      let lang = item.observation.language
      guard lang != .other else { continue }
      if dominant == .japanese && lang == .chinese {
        let japaneseElsewhereInFrame = group.enumerated().contains { otherIdx, otherRow in
          otherIdx != rowIndex
            && otherRow.items.contains { $0.frame == item.frame && $0.observation.language == .japanese }
        }
        if !japaneseElsewhereInFrame {
          observed.insert(.japanese)
          continue
        }
      }
      observed.insert(lang)
    }
    return observed.isEmpty ? [dominant] : observed
  }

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
      // Ignore neutral/numeric `.other` observations when a concrete script was observed on the same line band.
      let concrete = counts.filter { $0.key != .other }
      let pool = concrete.isEmpty ? counts : concrete
      func tiePriority(_ lang: SubtitleLanguage) -> Int {
        switch lang {
        case .japanese: 3
        case .chinese: 2
        case .english: 1
        case .other: 0
        }
      }
      return pool.max { a, b in
        if a.value != b.value { return a.value < b.value }
        return tiePriority(a.key) < tiePriority(b.key)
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
      let bestIndex = rows.indices.filter { idx in
        let row = rows[idx]
        guard row.height > 0, b.height > 0 else { return false }
        guard
          abs(row.midY - b.midY) < 0.5 * max(row.height, b.height)
            && (0.60...1.70).contains(b.height / row.height)
        else { return false }
        // Two vertically stacked lines in the same frame must never merge into one row band.
        let sameFrameItems = row.items.filter { $0.frame == item.frame }
        if !sameFrameItems.isEmpty {
          let sharesHorizontalBand = sameFrameItems.contains { existing in
            let a = existing.observation.box
            let shared = min(a.maxY, b.maxY) - max(a.y, b.y)
            return shared > 0.55 * min(a.height, b.height)
          }
          if !sharesHorizontalBand { return false }
        }
        return true
      }.min { abs(rows[$0].midY - b.midY) < abs(rows[$1].midY - b.midY) }

      if let bestIndex {
        rows[bestIndex].items.append(item)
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
