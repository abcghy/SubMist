import AppKit
import Observation
import SubMistCore

/// The blur over one app's player window, along with its hover toolbar and adjust frame.
@MainActor
@Observable
final class AppBlur: Identifiable {
  /// Avoids a retain cycle because `CADisplayLink` strongly holds its target until invalidated.
  @MainActor
  private final class BounceProxy: NSObject {
    weak var blur: AppBlur?
    init(blur: AppBlur) { self.blur = blur }
    @objc func tick(_ link: CADisplayLink) { blur?.advanceBounce(link) }
  }

  let bundleIdentifier: String?
  let domain: WebsiteDomain?
  var profileID: String? { bundleIdentifier.map { $0 + (domain.map { "/" + $0.name } ?? "") } }
  let appName: String
  let owner: Int
  var isShown = true {
    didSet {
      guard isShown != oldValue else { return }
      if !isShown {
        isAdjusting = false
        hide()
      }
      onStateChange?()
    }
  }
  var isAdjusting = false {
    didSet {
      guard isAdjusting != oldValue else { return }
      handleAdjustingChanged()
      onStateChange?()
    }
  }

  @ObservationIgnored let panel = BlurPanel()
  @ObservationIgnored private(set) var adjustPanel: AdjustPanel?
  @ObservationIgnored private(set) var toolbarPanel: ToolbarPanel!
  @ObservationIgnored private(set) var area: RelativeArea {
    didSet { referenceSize = playerFrame.size }
  }
  @ObservationIgnored private(set) var referenceSize: Size
  @ObservationIgnored var resizeBehavior: ResizeBehavior = .proportional {
    didSet { if oldValue != resizeBehavior { cancelResizeDetection() } }
  }
  @ObservationIgnored private var resizeDetection = ResizeDetection()
  @ObservationIgnored var resizeTask: Task<Void, Never>?
  @ObservationIgnored var onResizeSettled: ((AppBlur) -> Void)?

  func cancelResizeDetection() {
    resizeDetection = ResizeDetection()
    resizeTask?.cancel()
    resizeTask = nil
  }

  private var resolvedArea: Rect {
    resizeBehavior.resolve(area, reference: referenceSize, in: playerFrame)
  }

  @ObservationIgnored private var tracker: PlayerTracker
  @ObservationIgnored private var playerFrame: Rect
  @ObservationIgnored private var lastRemembered = Date.distantPast
  @ObservationIgnored private(set) var currentVisibleArea: Rect
  @ObservationIgnored private var liveDragArea: Rect?
  @ObservationIgnored private var isDraggingAdjust = false
  @ObservationIgnored private var isToolbarBlocked = false
  @ObservationIgnored private var adjustNotice: String?
  @ObservationIgnored private var pendingAdjustNotice: String?
  var isScanning = false {
    didSet {
      guard isScanning != oldValue else { return }
      handleScanningChanged()
    }
  }
  var style: BlurStyle { didSet { onStateChange?() } }
  var strength: BlurStrength { didSet { onStateChange?() } }
  @ObservationIgnored private var lastPeeking = false
  @ObservationIgnored private var lastWindows: [WindowSnapshot] = []
  @ObservationIgnored private(set) var lastPlayerID: Int

  var visibleArea: Rect { currentVisibleArea }
  var currentPlayerFrame: Rect { playerFrame }

  @ObservationIgnored private(set) var hoverMachine: ToolbarHoverMachine
  /// Shared hover toolbar settings; a change applies from the next dwell and animation.
  @ObservationIgnored var toolbarPreferences: ToolbarPreferences {
    didSet {
      hoverMachine.showDelay = toolbarPreferences.hoverDelay.seconds
      toolbarPanel.animationSpeed = toolbarPreferences.animationSpeed
    }
  }
  @ObservationIgnored private var hoverTimer: Timer?
  @ObservationIgnored private var bounceX = SpringValue(value: 0)
  @ObservationIgnored private var bounceY = SpringValue(value: 0)
  @ObservationIgnored private var bounceW = SpringValue(value: 0)
  @ObservationIgnored private var bounceH = SpringValue(value: 0)
  @ObservationIgnored private var bounceDisplayLink: CADisplayLink?
  @ObservationIgnored private var bounceLastTimestamp: CFTimeInterval?

  @ObservationIgnored var onStateChange: (() -> Void)?
  @ObservationIgnored var onManualAreaEdit: (() -> Void)?
  @ObservationIgnored var onPeekChange: ((Bool) -> Void)?
  @ObservationIgnored var onRedrawRequested: (() -> Void)?
  @ObservationIgnored var onDetectSubtitlesRequested: (() -> Void)?
  @ObservationIgnored var onVisualFrameChange: ((Rect, Rect) -> Void)?

  nonisolated var id: Int { owner }

  init(
    area: RelativeArea, player: WindowSnapshot, style: BlurStyle = .glass, strength: BlurStrength = .medium, domain: WebsiteDomain? = nil,
    referenceSize: Size? = nil, toolbarPreferences: ToolbarPreferences = ToolbarPreferences()
  ) {
    self.domain = domain
    self.toolbarPreferences = toolbarPreferences
    hoverMachine = ToolbarHoverMachine(showDelay: toolbarPreferences.hoverDelay.seconds)
    owner = player.owner
    let app = NSRunningApplication(processIdentifier: pid_t(player.owner))
    bundleIdentifier = app?.bundleIdentifier
    appName = app?.localizedName ?? "?"
    self.referenceSize = referenceSize ?? player.frame.size
    self.area = area
    playerFrame = player.frame
    currentVisibleArea = area.resolved(in: player.frame)
    self.style = style
    self.strength = strength
    lastPlayerID = player.id
    let windows = WindowList.initialWindows(safariOwner: app?.bundleIdentifier == "com.apple.Safari" ? player.owner : nil)
    tracker = PlayerTracker(
      player: player, existing: windows.ids, screens: NSScreen.screens.map { Rect(appKit: $0.frame) },
      safariOffScreen: windows.safariOffScreen)

    toolbarPanel = ToolbarPanel(
      style: style,
      strength: strength,
      animationSpeed: toolbarPreferences.animationSpeed,
      callbacks: ToolbarPanel.Callbacks(
        onPeekChange: { [weak self] peeking in self?.onPeekChange?(peeking) },
        onAdjust: { [weak self] in self?.isAdjusting = true },
        onDetectSubtitles: { [weak self] in self?.onDetectSubtitlesRequested?() },
        onClose: { [weak self] in self?.isShown = false },
        onRedraw: { [weak self] in
          guard let self else { return }
          isAdjusting = false
          onRedrawRequested?()
        },
        onResetDefault: { [weak self] in self?.resetToDefaultPosition() },
        onDone: { [weak self] in self?.isAdjusting = false },
        onStyleChange: { [weak self] style in self?.style = style },
        onStrengthChange: { [weak self] strength in self?.strength = strength },
        onPopoverVisibilityChange: { [weak self] _ in self?.refreshHoverAfterControlChange() }
      )
    )
  }

  var isRunning: Bool {
    if let app = NSRunningApplication(processIdentifier: pid_t(owner)) {
      return !app.isTerminated
    }
    return kill(pid_t(owner), 0) == 0 || errno == EPERM
  }

  var ownWindowIDs: Set<Int> {
    var ids: Set<Int> = [panel.windowNumber]
    ids.formUnion(toolbarPanel.ownWindowIDs)
    if let adjustPanel { ids.formUnion(adjustPanel.ownWindowIDs) }
    ids.remove(-1)
    return ids
  }

  /// Puts the blur where it belongs. Returns true when the player has moved since the last call.
  @discardableResult
  func update(windows: [WindowSnapshot], enabled: Bool, peeking: Bool = false) -> Bool {
    lastPeeking = peeking
    lastWindows = windows
    toolbarPanel.sync(style: style, strength: strength, isPeeking: peeking)

    let screens = NSScreen.screens.map { Rect(appKit: $0.frame) }
    guard enabled, isShown, let player = tracker.locate(onScreen: windows, screens: screens, existing: WindowList.existingIDs) else {
      hide()
      return false
    }
    if player.id == tracker.player, Date().timeIntervalSince(lastRemembered) > 5 {
      tracker.remember(existing: WindowList.existingIDs())
      lastRemembered = Date()
    }
    let moved = player.frame != playerFrame
    let previousSize = playerFrame.size
    if moved && bounceDisplayLink != nil {
      stopBounceAnimation()
      liveDragArea = nil
    }
    if previousSize != player.frame.size || lastPlayerID != player.id {
      resizeTask?.cancel()
      resizeTask = nil
    }
    playerFrame = player.frame
    lastPlayerID = player.id

    let visible = liveDragArea ?? resolvedArea
    currentVisibleArea = visible
    panel.cover(visible, style: style, strength: strength)
    stack(over: player, area: visible, windows: windows)
    panel.setPeeking(peeking)
    panel.setAdjusting(isAdjusting)
    panel.setScanning(isScanning)

    if resizeBehavior == .redetect && panel.isVisible && !isAdjusting && !isScanning && !peeking {
      if resizeDetection.shouldDetect(from: previousSize, to: playerFrame.size, now: ProcessInfo.processInfo.systemUptime) {
        onResizeSettled?(self)
      }
    } else if resizeBehavior == .redetect {
      cancelResizeDetection()
    }

    isToolbarBlocked = OverlayStacking.isToolbarBlocked(
      windows: windows, player: player.id, ownWindowIDs: ownWindowIDs, area: visible, toolbar: toolbarPanel.visibleToolbarFrame)

    if isAdjusting {
      showAdjustPanel(visible, becomeKey: false)
      if !isDraggingAdjust {
        toolbarPanel.show(
          mode: .adjust, bar: visible, screen: screenForToolbar(), playerBounds: playerFrame, anchorX: nil, adjustNotice: adjustNotice)
      }
    } else if isScanning {
      adjustPanel?.orderOut(nil)
      hoverMachine.dismiss()
      cancelHoverTimer()
      panel.setHintOpacity(0)
      toolbarPanel.hide()
    } else {
      adjustPanel?.orderOut(nil)
      if isToolbarBlocked {
        hoverMachine.setBlocked(true)
        cancelHoverTimer()
        applyHoverPhase()
      } else if moved && toolbarPanel.isVisible {
        toolbarPanel.reposition(bar: visible, screen: screenForToolbar(), playerBounds: playerFrame)
      }
    }
    return moved
  }

  func setPeeking(_ peeking: Bool, now: Double = ProcessInfo.processInfo.systemUptime) {
    if peeking { cancelResizeDetection() }
    lastPeeking = peeking
    panel.setPeeking(peeking)
    toolbarPanel.sync(style: style, strength: strength, isPeeking: peeking)
    if !isAdjusting {
      let mouse = currentPointer()
      hoverMachine.setPeeking(
        peeking, pointer: mouse, at: now, bar: currentVisibleArea, toolbar: toolbarPanel.visibleToolbarFrame,
        popover: toolbarPanel.visiblePopoverFrame, isBlocked: isToolbarBlocked)
      applyHoverPhase()
      scheduleHoverTimer(now: now)
    }
  }

  func handlePointerMoved(_ point: Point, now: Double = ProcessInfo.processInfo.systemUptime) {
    guard isShown, panel.isVisible, !isAdjusting, !isScanning else { return }
    hoverMachine.pointerMoved(
      to: point, at: now, bar: currentVisibleArea, toolbar: toolbarPanel.visibleToolbarFrame,
      popover: toolbarPanel.visiblePopoverFrame, isBlocked: isToolbarBlocked, isPeeking: lastPeeking)
    applyHoverPhase()
    scheduleHoverTimer(now: now)
  }

  func handlePointerClicked(_ point: Point, now: Double = ProcessInfo.processInfo.systemUptime) {
    if isAdjusting {
      let onAdjust = adjustPanel.map { Rect(appKit: $0.frame).contains(point) } ?? false
      let onToolbar = toolbarPanel.visibleToolbarFrame?.contains(point) ?? false
      if !onAdjust && !onToolbar {
        isAdjusting = false
      }
      return
    }
    if toolbarPanel.isStylePopoverOpen {
      let onPopover = toolbarPanel.visiblePopoverFrame?.contains(point) ?? false
      let onToolbar = toolbarPanel.visibleToolbarFrame?.contains(point) ?? false
      if !onPopover && !onToolbar {
        toolbarPanel.setStylePopoverOpen(false)
      }
    }
    guard isShown, panel.isVisible else { return }
    hoverMachine.pointerClicked(
      at: point, at: now, bar: currentVisibleArea, toolbar: toolbarPanel.visibleToolbarFrame,
      popover: toolbarPanel.visiblePopoverFrame)
    applyHoverPhase()
    scheduleHoverTimer(now: now)
  }

  /// Advances the hover state machine to `now` (used by the timer and automated checks).
  func advanceHover(to now: Double) {
    guard isShown, panel.isVisible, !isAdjusting, !isScanning else {
      cancelHoverTimer()
      return
    }
    hoverMachine.advance(to: now)
    applyHoverPhase()
    scheduleHoverTimer(now: now)
  }

  func hide() {
    cancelResizeDetection()
    stopBounceAnimation()
    liveDragArea = nil
    isDraggingAdjust = false
    adjustNotice = nil
    pendingAdjustNotice = nil
    cancelHoverTimer()
    hoverMachine.dismiss()
    panel.setHintOpacity(0)
    panel.setAdjusting(false)
    panel.setScanning(false)
    if panel.isVisible { panel.orderOut(nil) }
    adjustPanel?.orderOut(nil)
    toolbarPanel.hide(immediate: true)
  }

  func enterAdjustMode(notice: String? = nil) {
    adjustNotice = notice
    if isAdjusting {
      handleAdjustingChanged()
    } else {
      isAdjusting = true
    }
  }

  /// Glides the blur bar smoothly to `targetRelative` using the design spec spring (`0.50 s`, bounce `0.14`).
  /// Optionally enters adjust mode with `enterAdjustWithNotice` once aligned (used for static OCR candidates).
  func animateToArea(
    _ targetRelative: RelativeArea,
    duration: Double = 0.50,
    bounce: Double = 0.14,
    enterAdjustWithNotice: String? = nil
  ) {
    stopBounceAnimation()
    let from = currentVisibleArea
    area = targetRelative
    let to = targetRelative.resolved(in: playerFrame)

    let reducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let alreadyThere =
      abs(from.x - to.x) < 0.5 && abs(from.y - to.y) < 0.5
      && abs(from.width - to.width) < 0.5 && abs(from.height - to.height) < 0.5
    if reducedMotion || !panel.isVisible || alreadyThere {
      liveDragArea = nil
      currentVisibleArea = to
      panel.cover(to, style: style, strength: strength)
      onVisualFrameChange?(to, playerFrame)
      onStateChange?()
      if let notice = enterAdjustWithNotice {
        enterAdjustMode(notice: notice)
      }
      return
    }

    // Hold the visual frame at `from` before persisting so `onStateChange`'s synchronous refresh never flashes `to` for one frame.
    liveDragArea = from
    pendingAdjustNotice = enterAdjustWithNotice
    startSpringFrameAnimation(from: from, to: to, duration: duration, bounce: bounce)
    onStateChange?()
  }

  /// Updates the stored relative area without showing or animating the panel (used when switching mask language
  /// while the blur is hidden or on another Space so it reappears already aligned to the new language).
  func updateAreaSilently(_ targetRelative: RelativeArea) {
    stopBounceAnimation()
    liveDragArea = nil
    area = targetRelative
    let resolved = targetRelative.resolved(in: playerFrame)
    currentVisibleArea = resolved
    if panel.isVisible {
      panel.cover(resolved, style: style, strength: strength)
    }
    onStateChange?()
  }

  func toolbarScreen() -> Rect {
    screenForToolbar()
  }

  func resetToDefaultPosition() {
    stopBounceAnimation()
    liveDragArea = nil
    let target = RelativeArea.defaultArea(in: playerFrame)
    area = RelativeArea(target, in: playerFrame)
    currentVisibleArea = target
    panel.cover(target, style: style, strength: strength)
    if isAdjusting {
      adjustPanel?.cover(target, playerFrame: playerFrame)
      toolbarPanel.show(mode: .adjust, bar: target, screen: screenForToolbar(), playerBounds: playerFrame, anchorX: nil)
    }
    onManualAreaEdit?()
    onStateChange?()
  }

  func nudge(dx: Double, dy: Double) {
    stopBounceAnimation()
    liveDragArea = nil
    let next = currentVisibleArea.nudged(dx: dx, dy: dy, within: playerFrame)
    area = RelativeArea(next, in: playerFrame)
    currentVisibleArea = next
    panel.cover(next, style: style, strength: strength)
    adjustPanel?.cover(next, playerFrame: playerFrame)
    if isAdjusting && !isDraggingAdjust {
      toolbarPanel.show(mode: .adjust, bar: next, screen: screenForToolbar(), playerBounds: playerFrame, anchorX: nil)
    }
    onManualAreaEdit?()
    onStateChange?()
  }

  private func handleAdjustingChanged() {
    cancelResizeDetection()
    stopBounceAnimation()
    liveDragArea = nil
    isDraggingAdjust = false
    if !isAdjusting { adjustNotice = nil }
    cancelHoverTimer()
    hoverMachine.dismiss()
    panel.setHintOpacity(0)
    panel.setAdjusting(isAdjusting)

    if isAdjusting && isShown && panel.isVisible {
      let visible = resolvedArea
      currentVisibleArea = visible
      showAdjustPanel(visible, becomeKey: true)
      toolbarPanel.show(
        mode: .adjust, bar: visible, screen: screenForToolbar(), playerBounds: playerFrame, anchorX: nil, adjustNotice: adjustNotice)
    } else {
      adjustPanel?.orderOut(nil)
      toolbarPanel.hide()
    }
  }

  private func handleScanningChanged() {
    panel.setScanning(isScanning)
    if isScanning {
      cancelResizeDetection()
      if isAdjusting { isAdjusting = false }
      cancelHoverTimer()
      hoverMachine.dismiss()
      panel.setHintOpacity(0)
      toolbarPanel.hide()
    }
  }

  private func applyHoverPhase() {
    guard !isAdjusting, !isScanning else { return }
    switch hoverMachine.phase {
    case .idle, .hint:
      panel.setHintOpacity(hoverMachine.phase == .hint ? 0.45 : 0)
      guard let pointerX = hoverMachine.pendingAnchorX else {
        toolbarPanel.hide()
        return
      }
      let anchorX = toolbarPreferences.alignment.anchorX(pointerX: pointerX)
      let screen = screenForToolbar()
      // The warm-up windows float above other apps just like the toolbar, so they need the same clear spot.
      if isHoverToolbarBlocked(screen: screen, anchorX: anchorX) {
        toolbarPanel.hide()
      } else {
        toolbarPanel.prepareHover(bar: currentVisibleArea, screen: screen, playerBounds: playerFrame, anchorX: anchorX)
      }
    case .visible(let pointerX):
      let anchorX = toolbarPreferences.alignment.anchorX(pointerX: pointerX)
      let screen = screenForToolbar()
      if isHoverToolbarBlocked(screen: screen, anchorX: anchorX) {
        isToolbarBlocked = true
        hoverMachine.setBlocked(true)
        cancelHoverTimer()
        panel.setHintOpacity(0)
        toolbarPanel.hide()
        return
      }
      panel.setHintOpacity(lastPeeking ? 0 : 0.30)
      toolbarPanel.show(mode: .hover, bar: currentVisibleArea, screen: screen, playerBounds: playerFrame, anchorX: anchorX)
    }
  }

  /// The toolbar frame is only known once it shows, so `isToolbarBlocked` cannot see a window over where it would rest.
  private func isHoverToolbarBlocked(screen: Rect, anchorX: Double?) -> Bool {
    let layout = toolbarPanel.hoverLayout(bar: currentVisibleArea, screen: screen, playerBounds: playerFrame, anchorX: anchorX)
    return OverlayStacking.isToolbarBlocked(
      windows: lastWindows, player: lastPlayerID, ownWindowIDs: ownWindowIDs, area: currentVisibleArea, toolbar: layout.frame)
  }

  private func scheduleHoverTimer(now: Double) {
    cancelHoverTimer()
    guard let deadline = hoverMachine.nextDeadline else { return }
    let delay = max(0.005, deadline - now)
    let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.advanceHover(to: ProcessInfo.processInfo.systemUptime)
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    hoverTimer = timer
  }

  private func cancelHoverTimer() {
    hoverTimer?.invalidate()
    hoverTimer = nil
  }

  private func refreshHoverAfterControlChange() {
    guard hoverMachine.phase.isVisible else { return }
    let now = ProcessInfo.processInfo.systemUptime
    hoverMachine.pointerMoved(
      to: currentPointer(), at: now, bar: currentVisibleArea, toolbar: toolbarPanel.visibleToolbarFrame,
      popover: toolbarPanel.visiblePopoverFrame, isBlocked: isToolbarBlocked, isPeeking: lastPeeking)
    scheduleHoverTimer(now: now)
  }

  private func stack(over player: WindowSnapshot, area: Rect, windows: [WindowSnapshot]) {
    let others = windows.filter { $0.owner != Int(getpid()) }
    let stacking =
      isAdjusting ? .floating : OverlayStacking.decide(windows: others, player: player.id, overlay: panel.windowNumber, area: area)
    switch stacking {
    case .hidden:
      hide()
    case .floating:
      if panel.level != .floating || !panel.isVisible {
        panel.level = .floating
        panel.orderFrontRegardless()
      }
    case .directlyAbovePlayer:
      let mine = windows.firstIndex { $0.id == panel.windowNumber }
      let target = windows.firstIndex { $0.id == player.id } ?? 0
      let inPlace =
        panel.level == .normal
        && mine.map { m in
          m < target && !windows[m..<target].contains { $0.isNormalLevel && $0.owner != Int(getpid()) && $0.frame.overlaps(area) }
        } ?? false
      if !inPlace {
        panel.level = .normal
        panel.order(.above, relativeTo: player.id)
      }
    }
  }

  private func showAdjustPanel(_ visible: Rect, becomeKey: Bool) {
    let adjust =
      adjustPanel
      ?? AdjustPanel(
        callbacks: AdjustPanel.Callbacks(
          onDrag: { [weak self] from, edges, dx, dy in
            guard let self else { return DragResult(rect: from, snappedCenterX: false) }
            stopBounceAnimation()
            let result = from.draggedWithFeedback(edges, dx: dx, dy: dy, within: playerFrame)
            liveDragArea = result.rect
            currentVisibleArea = result.rect
            panel.cover(result.rect, style: style, strength: strength)
            adjustPanel?.cover(result.rect, playerFrame: playerFrame)
            return result
          },
          onDragEnd: { [weak self] current, _ in
            guard let self else { return }
            onManualAreaEdit?()
            let clamped = current.clamped(within: playerFrame)
            let reducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            if !reducedMotion && (abs(clamped.x - current.x) > 0.5 || abs(clamped.y - current.y) > 0.5) {
              startBounceBack(from: current, to: clamped)
            } else {
              liveDragArea = nil
              area = RelativeArea(clamped, in: playerFrame)
              currentVisibleArea = clamped
              panel.cover(clamped, style: style, strength: strength)
              adjustPanel?.cover(clamped, playerFrame: playerFrame)
              onStateChange?()
            }
          },
          onDragActiveChange: { [weak self] active in
            guard let self else { return }
            isDraggingAdjust = active
            if active {
              adjustNotice = nil
              toolbarPanel.hide()
            } else if isAdjusting {
              toolbarPanel.show(
                mode: .adjust, bar: currentVisibleArea, screen: screenForToolbar(), playerBounds: playerFrame, anchorX: nil,
                adjustNotice: adjustNotice)
            }
          },
          onNudge: { [weak self] dx, dy in self?.nudge(dx: dx, dy: dy) },
          onDone: { [weak self] in self?.isAdjusting = false }
        )
      )
    adjustPanel = adjust
    adjust.cover(visible, playerFrame: playerFrame, becomeKey: becomeKey)
  }

  private func startBounceBack(from: Rect, to: Rect) {
    stopBounceAnimation()
    area = RelativeArea(to, in: playerFrame)
    liveDragArea = from
    startSpringFrameAnimation(from: from, to: to, duration: 0.40, bounce: 0.18)
    onStateChange?()
  }

  private func startSpringFrameAnimation(from: Rect, to: Rect, duration: Double, bounce: Double) {
    bounceX.snap(to: from.x)
    bounceY.snap(to: from.y)
    bounceW.snap(to: from.width)
    bounceH.snap(to: from.height)
    bounceX.setTarget(to.x, duration: duration, bounce: bounce, reducedMotion: false)
    bounceY.setTarget(to.y, duration: duration, bounce: bounce, reducedMotion: false)
    bounceW.setTarget(to.width, duration: duration, bounce: bounce, reducedMotion: false)
    bounceH.setTarget(to.height, duration: duration, bounce: bounce, reducedMotion: false)
    bounceLastTimestamp = nil
    guard let contentView = panel.contentView else {
      liveDragArea = nil
      return
    }
    let link = contentView.displayLink(target: BounceProxy(blur: self), selector: #selector(BounceProxy.tick(_:)))
    link.add(to: .main, forMode: .common)
    bounceDisplayLink = link
  }

  private func advanceBounce(_ link: CADisplayLink) {
    let rawDT = bounceLastTimestamp.map { link.timestamp - $0 } ?? (link.targetTimestamp - link.timestamp)
    bounceLastTimestamp = link.timestamp
    let dt = max(1.0 / 240, min(rawDT, 0.1))
    bounceX.step(dt: dt)
    bounceY.step(dt: dt)
    bounceW.step(dt: dt)
    bounceH.step(dt: dt)
    let frame = Rect(
      x: bounceX.value, y: bounceY.value,
      width: max(1, bounceW.value), height: max(1, bounceH.value))
    liveDragArea = frame
    currentVisibleArea = frame
    panel.cover(frame, style: style, strength: strength)
    onVisualFrameChange?(frame, playerFrame)
    if isAdjusting {
      adjustPanel?.cover(frame, playerFrame: playerFrame)
      if !isDraggingAdjust {
        toolbarPanel.reposition(bar: frame, screen: screenForToolbar(), playerBounds: playerFrame)
      }
    }
    if bounceX.isSettled && bounceY.isSettled && bounceW.isSettled && bounceH.isSettled {
      let notice = pendingAdjustNotice
      stopBounceAnimation()
      liveDragArea = nil
      let final = resolvedArea
      currentVisibleArea = final
      panel.cover(final, style: style, strength: strength)
      onVisualFrameChange?(final, playerFrame)
      onStateChange?()
      if let notice {
        enterAdjustMode(notice: notice)
      }
    }
  }

  private func stopBounceAnimation() {
    bounceDisplayLink?.invalidate()
    bounceDisplayLink = nil
    bounceLastTimestamp = nil
    pendingAdjustNotice = nil
  }

  private func screenForToolbar() -> Rect {
    let screens = NSScreen.screens
    let center = Point(x: currentVisibleArea.midX, y: currentVisibleArea.midY)
    let matched =
      screens.first { Rect(appKit: $0.frame).contains(center) }
      ?? screens.first { Rect(appKit: $0.frame).overlaps(currentVisibleArea) }
      ?? NSScreen.main
      ?? screens.first
    guard let matched else { return Rect(x: 0, y: 0, width: 1920, height: 1080) }
    let full = Rect(appKit: matched.frame)
    let visible = Rect(appKit: matched.visibleFrame)
    // In fullscreen spaces the player covers the menu bar; on the desktop, keep the toolbar clear of the menu bar and Dock.
    let coversMenuBar = playerFrame.y <= full.y + 2 && playerFrame.height >= full.height - 2
    return coversMenuBar ? full : visible
  }

  private func currentPointer() -> Point {
    let origin = Rect(appKit: NSRect(origin: NSEvent.mouseLocation, size: .zero))
    return Point(x: origin.x, y: origin.y)
  }
}
