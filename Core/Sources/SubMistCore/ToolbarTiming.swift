/// Current visibility phase of the hover toolbar.
public enum ToolbarHoverPhase: Equatable, Sendable {
  /// Hidden; no visual reaction on the blur bar.
  case idle
  /// Pointer dwelled for `hintDelay` on the blur bar: subtle border pre-cue before the toolbar slides out.
  case hint
  /// Toolbar is visible, horizontally anchored near `anchorX`.
  case visible(anchorX: Double)

  public var isVisible: Bool {
    if case .visible = self { return true }
    return false
  }
}

/// Pure state machine governing when the hover toolbar appears and dismisses.
/// All timing rules match `docs/design/README.md`:
/// - Pass-through quickly: no reaction.
/// - Dwell on the blur bar moving <= 24 pt: hint at `hintDelay`, toolbar at `showDelay` (design: 0.18 s and 0.40 s).
/// - Click on the blur bar before `showDelay`: click passes through and suppresses dwell until leaving the bar.
/// - Leave blur bar + toolbar (+ popover) expanded by 16 pt: dismiss after 0.50 s.
/// - No pointer movement for 3.0 s while toolbar is visible (outside toolbar/popover): dismiss, and require > 24 pt movement to restart.
public struct ToolbarHoverMachine: Equatable, Sendable {
  public static let defaultShowDelay = 0.40
  /// The design's hint comes at 0.18 s of 0.40 s; shorter dwells keep the same proportion.
  public static let hintRatio = 0.45
  public static let moveThreshold = 24.0
  public static let keepOutset = 16.0
  public static let leaveHideDelay = 0.50
  public static let idleHideDelay = 3.00

  public private(set) var phase: ToolbarHoverPhase = .idle
  /// Takes effect from the next dwell.
  public var showDelay: Double
  /// Whole milliseconds, so the design's 0.40 s still gives exactly 0.18 s.
  public var hintDelay: Double { (showDelay * Self.hintRatio * 1000).rounded() / 1000 }

  private var dwellAnchor: Point?
  private var lastPointer: Point?
  private var hintDeadline: Double?
  private var showDeadline: Double?
  private var leaveHideDeadline: Double?
  private var idleHideDeadline: Double?
  private var clickSuppressed = false
  private var parkedAnchor: Point?

  public init(showDelay: Double = Self.defaultShowDelay) {
    self.showDelay = showDelay
  }

  public var pendingAnchorX: Double? { showDeadline == nil ? nil : lastPointer?.x }

  /// Earliest timestamp when `advance(to:)` should next be called, or nil when completely idle.
  public var nextDeadline: Double? {
    [hintDeadline, showDeadline, leaveHideDeadline, idleHideDeadline].compactMap { $0 }.min()
  }

  /// Processes a pointer movement at `now` (monotonic seconds).
  public mutating func pointerMoved(
    to point: Point, at now: Double, bar: Rect, toolbar: Rect?, popover: Rect?, isBlocked: Bool, isPeeking: Bool
  ) {
    let moved = lastPointer != point
    lastPointer = point

    if isBlocked {
      dismiss()
      return
    }

    switch phase {
    case .idle, .hint:
      guard bar.contains(point) else {
        clearDwell()
        clickSuppressed = false
        parkedAnchor = nil
        phase = .idle
        return
      }
      if clickSuppressed { return }
      if let parked = parkedAnchor {
        if parked.distance(to: point) <= Self.moveThreshold { return }
        parkedAnchor = nil
      }
      let exceededThreshold = dwellAnchor.map { $0.distance(to: point) > Self.moveThreshold } ?? true
      if exceededThreshold {
        dwellAnchor = point
        phase = .idle
        hintDeadline = now + hintDelay
        showDeadline = now + showDelay
      }

    case .visible:
      if isPeeking {
        leaveHideDeadline = nil
        idleHideDeadline = nil
        return
      }
      let onToolbar = toolbar?.expanded(by: Self.keepOutset).contains(point) ?? false
      let onPopover = popover?.expanded(by: Self.keepOutset).contains(point) ?? false
      if onToolbar || onPopover {
        leaveHideDeadline = nil
        idleHideDeadline = nil
      } else if bar.expanded(by: Self.keepOutset).contains(point) {
        leaveHideDeadline = nil
        if moved || idleHideDeadline == nil {
          idleHideDeadline = now + Self.idleHideDelay
        }
      } else {
        idleHideDeadline = nil
        if leaveHideDeadline == nil {
          leaveHideDeadline = now + Self.leaveHideDelay
        }
      }
    }
  }

  /// Processes a left click at `now`. Clicking the blur bar before `showDelay` cancels dwell until the pointer leaves the bar.
  public mutating func pointerClicked(at point: Point, at now: Double, bar: Rect, toolbar: Rect?, popover: Rect?) {
    lastPointer = point
    switch phase {
    case .idle, .hint:
      if bar.contains(point) {
        clearDwell()
        clickSuppressed = true
        phase = .idle
      }
    case .visible:
      // Clicking outside the toolbar/popover while on the blur bar passes through to the video; keep tracking normally.
      let onToolbar = toolbar?.contains(point) ?? false
      let onPopover = popover?.contains(point) ?? false
      if !onToolbar && !onPopover && !bar.expanded(by: Self.keepOutset).contains(point) {
        idleHideDeadline = nil
        if leaveHideDeadline == nil {
          leaveHideDeadline = now + Self.leaveHideDelay
        }
      }
    }
  }

  /// Advances any pending timers up to `now`.
  public mutating func advance(to now: Double) {
    switch phase {
    case .idle:
      if let show = showDeadline, now >= show {
        let anchorX = lastPointer?.x ?? dwellAnchor?.x ?? 0
        clearDwell()
        phase = .visible(anchorX: anchorX)
        idleHideDeadline = now + Self.idleHideDelay
      } else if let hint = hintDeadline, now >= hint {
        hintDeadline = nil
        phase = .hint
      }

    case .hint:
      if let show = showDeadline, now >= show {
        let anchorX = lastPointer?.x ?? dwellAnchor?.x ?? 0
        clearDwell()
        phase = .visible(anchorX: anchorX)
        idleHideDeadline = now + Self.idleHideDelay
      }

    case .visible:
      if let leave = leaveHideDeadline, now >= leave {
        leaveHideDeadline = nil
        idleHideDeadline = nil
        phase = .idle
      } else if let idle = idleHideDeadline, now >= idle {
        leaveHideDeadline = nil
        idleHideDeadline = nil
        parkedAnchor = lastPointer
        phase = .idle
      }
    }
  }

  /// Updates whether the blur bar or toolbar is covered by another window.
  public mutating func setBlocked(_ blocked: Bool) {
    if blocked {
      dismiss()
    }
  }

  /// Keeps the toolbar open while holding peek, and resumes normal leave/idle timing when peek ends.
  public mutating func setPeeking(
    _ peeking: Bool, pointer: Point?, at now: Double, bar: Rect, toolbar: Rect?, popover: Rect?, isBlocked: Bool
  ) {
    guard phase.isVisible else { return }
    if peeking {
      leaveHideDeadline = nil
      idleHideDeadline = nil
    } else if let pointer {
      pointerMoved(to: pointer, at: now, bar: bar, toolbar: toolbar, popover: popover, isBlocked: isBlocked, isPeeking: false)
    } else {
      idleHideDeadline = now + Self.idleHideDelay
    }
  }

  /// Immediately resets to `.idle` and cancels all pending timers.
  public mutating func dismiss() {
    clearDwell()
    leaveHideDeadline = nil
    idleHideDeadline = nil
    clickSuppressed = false
    parkedAnchor = nil
    phase = .idle
  }

  private mutating func clearDwell() {
    dwellAnchor = nil
    hintDeadline = nil
    showDeadline = nil
  }
}
