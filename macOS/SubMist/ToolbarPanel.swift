import AppKit
import Observation
import SubMistCore
import SwiftUI

/// Floating non-activating toolbar (hover mode + adjust mode) and its anchored style popover.
/// Never takes keyboard focus and lets clicks outside the visible pills pass through to the video.
@MainActor
final class ToolbarPanel {
  enum Mode: Equatable, Hashable {
    case hover
    case adjust
  }

  struct Callbacks {
    var onPeekChange: (Bool) -> Void
    var onAdjust: () -> Void
    var onDetectSubtitles: () -> Void = {}
    var onClose: () -> Void
    var onRedraw: () -> Void
    var onResetDefault: () -> Void
    var onDone: () -> Void
    var onStyleChange: (BlurStyle) -> Void
    var onStrengthChange: (BlurStrength) -> Void
    var onPopoverVisibilityChange: (Bool) -> Void
  }

  static let horizontalBleed = 32.0
  static let verticalBleed = 56.0
  private static let popoverWidth = 256.0
  private static let popoverGaussianHeight = 128.0
  private static let popoverCompactHeight = 82.0
  fileprivate static let popoverBleed = 44.0
  private static let tooltipDelay = 0.60

  private let hover: ToolbarRow
  private let adjust: ToolbarRow
  private var row: ToolbarRow { model.mode == .hover ? hover : adjust }
  var panels: [NonActivatingPanel] { row.panels }
  var panel: NonActivatingPanel { panels[0] }
  private var dim = SpringValue(value: 1)
  var accessibilityForCheck: (motion: Bool, transparency: Bool)? {
    get { model.accessibilityForCheck }
    set { model.accessibilityForCheck = newValue }
  }
  var motions: [ToolbarMotion] { row.motions }
  var popoverMotion: ToolbarMotion { model.popoverMotion }
  /// Screen rectangles of the visible capsules at rest.
  var capsuleFrames: [Rect] { model.isPresented ? row.restingFrames : [] }
  /// The SwiftUI content of each visible capsule; animation moves these inside windows that stay put.
  var capsuleContents: [NSView] { row.contents }
  var animationSpeed: ToolbarAnimationSpeed {
    didSet {
      guard animationSpeed != oldValue else { return }
      for row in [hover, adjust] { row.setTiming(animationSpeed.timing) }
      model.popoverMotion.timing = animationSpeed.timing
    }
  }
  private var link: CADisplayLink?
  private var timestamp: Double?
  private final class Tick: NSObject {
    weak var owner: ToolbarPanel?
    @MainActor @objc func advance(_ link: CADisplayLink) {
      guard let owner else {
        link.invalidate()
        return
      }
      owner.advance(link)
    }
  }
  let popoverPanel: NonActivatingPanel
  private let popoverHost: FirstMouseHostingView<StylePopoverView>
  private let tooltipPanel: NonActivatingPanel

  private let model: ToolbarViewModel
  private let callbacks: Callbacks
  private var isHoldingOwnPeekButton = false
  private var tooltipWorkItem: DispatchWorkItem?
  private var lastScreen: Rect?
  private var lastAnchorX: Double?

  private(set) var placement: ToolbarLayout?
  private(set) var popoverPlacementFrame: Rect?

  var isVisible: Bool { model.isPresented }
  var isStylePopoverOpen: Bool { model.isStylePopoverOpen }
  var visibleToolbarFrame: Rect? { model.isPresented ? placement?.frame : nil }
  var visiblePopoverFrame: Rect? { model.isStylePopoverOpen ? popoverPlacementFrame : nil }
  var peekButtonFrame: Rect? {
    guard model.isPresented, model.mode == .hover, let placement, let local = model.peekButtonLocalRect else { return nil }
    return Rect(
      x: placement.frame.x + local.minX, y: placement.frame.y + local.minY, width: local.width, height: local.height)
  }
  var firstGroupFrame: Rect? {
    guard model.isPresented, model.mode == .hover, let placement, let local = model.firstGroupLocalRect else { return nil }
    return Rect(
      x: placement.frame.x + local.minX, y: placement.frame.y + local.minY, width: local.width, height: local.height)
  }
  var ownWindowIDs: Set<Int> {
    var ids: Set<Int> = Set((hover.windows + adjust.windows + [popoverPanel, tooltipPanel]).map(\.windowNumber))
    ids.remove(-1)
    return ids
  }

  init(style: BlurStyle, strength: BlurStrength, animationSpeed: ToolbarAnimationSpeed = .default, callbacks: Callbacks) {
    self.callbacks = callbacks
    self.animationSpeed = animationSpeed
    self.model = ToolbarViewModel(style: style, strength: strength, timing: animationSpeed.timing)
    hover = ToolbarRow(mode: .hover, timing: animationSpeed.timing)
    adjust = ToolbarRow(mode: .adjust, timing: animationSpeed.timing)

    popoverPanel = NonActivatingPanel(levelOffset: 3)
    tooltipPanel = NonActivatingPanel(levelOffset: 4)
    tooltipPanel.ignoresMouseEvents = true
    popoverHost = FirstMouseHostingView(rootView: StylePopoverView(model: model))
    popoverHost.sizingOptions = []
    let popoverContainer = MotionContainerView()
    popoverContainer.addSubview(popoverHost)
    popoverPanel.contentView = popoverContainer

    model.actions = ToolbarActions(
      onPeekChange: { [weak self] peeking in
        guard let self, peeking != isHoldingOwnPeekButton else { return }
        isHoldingOwnPeekButton = peeking
        if peeking && model.isStylePopoverOpen {
          setStylePopoverOpen(false)
        }
        hideTooltip()
        setPeeking(peeking)
        callbacks.onPeekChange(peeking)
      },
      onAdjust: { [weak self] in
        self?.hideTooltip()
        self?.setStylePopoverOpen(false)
        self?.callbacks.onAdjust()
      },
      onDetectSubtitles: { [weak self] in
        self?.hideTooltip()
        self?.setStylePopoverOpen(false)
        self?.callbacks.onDetectSubtitles()
      },
      onToggleStyle: { [weak self] in
        guard let self else { return }
        hideTooltip()
        setStylePopoverOpen(!model.isStylePopoverOpen)
      },
      onClose: { [weak self] in
        self?.hideTooltip()
        self?.setStylePopoverOpen(false)
        self?.callbacks.onClose()
      },
      onRedraw: { [weak self] in
        self?.hideTooltip()
        self?.callbacks.onRedraw()
      },
      onResetDefault: { [weak self] in
        self?.hideTooltip()
        self?.callbacks.onResetDefault()
      },
      onDone: { [weak self] in
        self?.hideTooltip()
        self?.callbacks.onDone()
      },
      onStyleChange: { [weak self] style in
        guard let self else { return }
        model.style = style
        callbacks.onStyleChange(style)
        repositionPopover()
      },
      onStrengthChange: { [weak self] strength in
        guard let self else { return }
        model.strength = strength
        callbacks.onStrengthChange(strength)
      },
      onTooltipHover: { [weak self] index, title, localRect in
        guard let self else { return }
        let screenRect = localRect.flatMap { rect in
          self.placement.map {
            Rect(x: $0.frame.x + self.row.origins[index] + rect.minX, y: $0.frame.y + rect.minY, width: rect.width, height: rect.height)
          }
        }
        self.scheduleTooltip(title: title, buttonRect: screenRect)
      },
      onStyleButtonFrame: { [weak self] localRect in
        self?.model.styleButtonLocalRect = localRect
        if self?.model.isStylePopoverOpen == true {
          self?.repositionPopover()
        }
      },
      onPeekButtonFrame: { [weak self] localRect in
        self?.model.peekButtonLocalRect = localRect
      },
      onFirstGroupFrame: { [weak self] localRect in
        self?.model.firstGroupLocalRect = localRect
      }
    )

    for row in [hover, adjust] {
      for i in row.windows.indices {
        let host = FirstMouseHostingView(rootView: ToolbarContentView(model: model, mode: row.mode, index: i))
        host.sizingOptions = [.intrinsicContentSize]
        row.install(host, at: i)
      }
    }

    let tooltipHost = NSHostingView(rootView: TooltipContentView(model: model))
    tooltipPanel.contentView = tooltipHost
  }

  private func setPeeking(_ peeking: Bool) {
    guard peeking != model.isPeeking else { return }
    model.isPeeking = peeking
    dim.setTarget(peeking ? 0.35 : 1, duration: 0.20, bounce: 0, reducedMotion: model.reduceMotion)
    updateAnimation()
  }

  /// Synchronizes shared style/strength and accessibility state from `BlurManager`.
  func sync(style: BlurStyle, strength: BlurStrength, isPeeking: Bool) {
    let styleChanged = model.style != style
    model.style = style
    model.strength = strength
    refreshAccessibility()
    setPeeking(isPeeking)
    if styleChanged && model.isStylePopoverOpen {
      repositionPopover()
    }
  }

  /// Where the hover toolbar rests for `bar`: the spot `prepareHover` warms and `show` then uses.
  func hoverLayout(bar: Rect, screen: Rect, playerBounds: Rect?, anchorX: Double?) -> ToolbarLayout {
    if hover.width == 0 { hover.measure(hasNotice: false) }
    return ToolbarLayout.compute(
      bar: bar, toolbarSize: Size(width: hover.width, height: ToolbarLayout.toolbarHeight),
      screen: screen, playerBounds: playerBounds, anchorX: anchorX)
  }

  // Let regular glass sample the player during dwell, before its first visible frame.
  func prepareHover(bar: Rect, screen: Rect, playerBounds: Rect?, anchorX: Double?) {
    guard model.usesAdaptiveGlass, !isVisible, hover.settled else { return }
    let layout = hoverLayout(bar: bar, screen: screen, playerBounds: playerBounds, anchorX: anchorX)
    if hover.preparing && hover.layout == layout { return }
    hover.layout = layout
    hover.preparing = true
    hover.render(dim: 1, dimSettled: true)
  }

  /// Shows or repositions the toolbar for `mode` around `bar` within `screen`.
  func show(mode: Mode, bar: Rect, screen: Rect, playerBounds: Rect?, anchorX: Double?, adjustNotice: String? = nil) {
    refreshAccessibility()
    hover.preparing = false
    let swapping = model.mode != mode && model.isPresented
    if model.mode != mode {
      setStylePopoverOpen(false)
      hideTooltip()
      row.present(false, immediate: model.reduceMotion)
      model.mode = mode
    }
    if mode == .adjust && model.adjustNotice != adjustNotice {
      model.adjustNotice = adjustNotice
      // Without a notice the visible capsules start at the controls, so address the notice by its fixed slot.
      (adjust.host(at: 0) as? FirstMouseHostingView<ToolbarContentView>)?.rootView =
        ToolbarContentView(model: model, mode: .adjust, index: 0)
      row.width = 0
    }
    lastScreen = screen
    lastAnchorX = anchorX
    if row.width == 0 { row.measure(hasNotice: model.adjustNotice != nil) }
    let size = Size(width: row.width, height: ToolbarLayout.toolbarHeight)
    let computed = ToolbarLayout.compute(bar: bar, toolbarSize: size, screen: screen, playerBounds: playerBounds, anchorX: anchorX)
    placement = computed
    row.layout = computed
    if !model.isPresented || swapping {
      model.isPresented = true
      row.present(true, swapping: swapping, immediate: model.reduceMotion)
    }
    updateAnimation()
    if model.isStylePopoverOpen {
      repositionPopover()
    }
  }

  /// Updates position while already visible (for example when the player window moves or resizes).
  func reposition(bar: Rect, screen: Rect, playerBounds: Rect?) {
    guard model.isPresented else { return }
    show(mode: model.mode, bar: bar, screen: screen, playerBounds: playerBounds, anchorX: lastAnchorX, adjustNotice: model.adjustNotice)
  }

  /// Smoothly dismisses the toolbar (and any open style popover / tooltip).
  func hide(immediate: Bool = false) {
    hideTooltip()
    setStylePopoverOpen(false, immediate: immediate)
    // Only end the shared toolbar peek if THIS toolbar's own button was being held.
    if isHoldingOwnPeekButton {
      isHoldingOwnPeekButton = false
      callbacks.onPeekChange(false)
    }
    guard model.isPresented || immediate || hover.preparing else { return }
    hover.preparing = false
    refreshAccessibility()
    model.isPresented = false
    for row in [hover, adjust] {
      row.present(false, immediate: immediate || model.reduceMotion)
    }
    updateAnimation()
  }

  func setStylePopoverOpen(_ open: Bool, immediate: Bool = false) {
    guard !open || (model.isPresented && model.mode == .hover) else { return }
    let changed = open != model.isStylePopoverOpen
    guard changed || (immediate && popoverPanel.isVisible) else { return }
    refreshAccessibility()
    model.isStylePopoverOpen = open
    model.popoverMotion.present(open, immediate: immediate || model.reduceMotion)
    if open {
      repositionPopover()
      popoverPanel.contentView?.layoutSubtreeIfNeeded()
      popoverPanel.alphaValue = popoverMotion.opacity
      if !popoverPanel.isVisible { popoverPanel.orderFrontRegardless() }
    }
    updateAnimation()
    if changed { callbacks.onPopoverVisibilityChange(open) }
  }

  // Reads the system settings outside the frame loop: on show, hide and every window-tracking sync,
  // which also follows the accessibility notification.
  private func refreshAccessibility() {
    model.refreshAccessibility()
    if model.reduceMotion && link != nil { snapToTargets() }
  }

  private func snapToTargets() {
    for row in [hover, adjust] { row.present(row.presented, immediate: true) }
    dim.snap(to: dim.target)
    model.popoverMotion.present(model.isStylePopoverOpen, immediate: true)
    updateAnimation()
  }

  /// Lets the checks step the animation by exact amounts instead of following the display.
  var manualClockForCheck = false {
    didSet {
      link?.invalidate()
      link = nil
      timestamp = nil
    }
  }

  func advanceForCheck(by dt: Double) {
    step(dt: dt)
  }

  private func advance(_ link: CADisplayLink) {
    // Each frame shows the state for when it reaches the screen, so the very first one already moves.
    let dt = min(0.04, link.targetTimestamp - (timestamp ?? link.timestamp))
    timestamp = link.targetTimestamp
    step(dt: dt)
  }

  private func step(dt: Double) {
    if model.reduceMotion {
      snapToTargets()
      return
    }
    for row in [hover, adjust] where !row.settled {
      for i in row.motions.indices { row.motions[i].step(dt: dt) }
    }
    dim.step(dt: dt)
    if !popoverMotion.isSettled { model.popoverMotion.step(dt: dt) }
    updateAnimation()
  }

  private func updateAnimation() {
    hover.render(dim: dim.value, dimSettled: dim.isSettled)
    adjust.render(dim: 1, dimSettled: true)
    if !model.isPresented && !panel.isVisible { placement = nil }
    if popoverPanel.isVisible {
      positionPopoverWindow()
      popoverPanel.alphaValue = popoverMotion.opacity
      if !model.isStylePopoverOpen && popoverMotion.opacity == 0 {
        popoverPanel.orderOut(nil)
        popoverPlacementFrame = nil
        model.popoverMotion.present(false, immediate: true)
      }
    }
    if hover.settled && adjust.settled && popoverMotion.isSettled && dim.isSettled {
      link?.invalidate()
      link = nil
      timestamp = nil
    } else if link == nil, !manualClockForCheck, let screen = panel.screen ?? NSScreen.main {
      let tick = Tick()
      tick.owner = self
      link = screen.displayLink(target: tick, selector: #selector(Tick.advance(_:)))
      link?.add(to: .main, forMode: .common)
    }
  }

  func triggerStylePopoverForCheck(_ open: Bool) {
    setStylePopoverOpen(open)
  }

  private func repositionPopover() {
    guard model.isStylePopoverOpen, let placement, let screen = lastScreen else { return }
    let hasGlass = if #available(macOS 26, *) { true } else { false }
    let effective = model.style.available(glass: hasGlass, gaussian: PrivateGaussian.isAvailable)
    let height = effective == .gaussian ? Self.popoverGaussianHeight : Self.popoverCompactHeight
    let size = Size(width: Self.popoverWidth, height: height)
    let styleCenterX: Double =
      if let local = model.styleButtonLocalRect {
        placement.frame.x + hover.origins[1] + local.midX
      } else {
        placement.frame.midX
      }
    let result = ToolbarLayout.popoverFrame(
      size: size, toolbar: placement, anchorButtonCenterX: styleCenterX, screen: screen)
    popoverPlacementFrame = result.frame
    model.popoverOpensBelow = result.opensBelow
    positionPopoverWindow()
  }

  private func positionPopoverWindow() {
    guard let frame = popoverPlacementFrame else { return }
    // The window holds the card's whole path, so each frame only moves the card inside it.
    let travel = (ToolbarMotion.popoverTravel * ToolbarMotion.maxOvershoot).rounded(.up)
    var target = frame.appKit.insetBy(dx: -Self.popoverBleed, dy: -Self.popoverBleed - travel)
    target.origin.x.round()
    target.origin.y.round()
    if popoverPanel.frame != target {
      popoverPanel.setFrame(target, display: false)
      popoverHost.setFrameSize(NSSize(width: target.width, height: target.height - 2 * travel))
    }
    let dy = popoverMotion.offsetY(side: model.popoverOpensBelow ? .below : .above)
    let origin = NSPoint(x: 0, y: travel + dy)
    if popoverHost.frame.origin != origin { popoverHost.setFrameOrigin(origin) }
  }

  private func scheduleTooltip(title: String?, buttonRect: Rect?) {
    tooltipWorkItem?.cancel()
    tooltipWorkItem = nil
    guard let title, let buttonRect, !model.isStylePopoverOpen, model.isPresented else {
      hideTooltip()
      return
    }
    let work = DispatchWorkItem { [weak self] in
      guard let self, self.model.isPresented, !self.model.isStylePopoverOpen else { return }
      self.showTooltip(title: title, buttonRect: buttonRect)
    }
    tooltipWorkItem = work
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.tooltipDelay, execute: work)
  }

  private func showTooltip(title: String, buttonRect: Rect) {
    model.tooltipText = title
    guard let host = tooltipPanel.contentView, let screen = lastScreen else { return }
    host.layoutSubtreeIfNeeded()
    let fit = host.fittingSize
    let w = max(44, fit.width.rounded(.up))
    let h = max(24, fit.height.rounded(.up))
    let below = placement?.side == .below
    let rawY = below ? buttonRect.maxY + 8 : buttonRect.y - 8 - h
    let x = max(screen.x + 12, min(buttonRect.midX - w / 2, screen.maxX - 12 - w))
    let y = max(screen.y + 12, min(rawY, screen.maxY - 12 - h))
    tooltipPanel.setFrame(Rect(x: x, y: y, width: w, height: h).appKit, display: true)
    if !tooltipPanel.isVisible { tooltipPanel.orderFrontRegardless() }
  }

  private func hideTooltip() {
    tooltipWorkItem?.cancel()
    tooltipWorkItem = nil
    model.tooltipText = nil
    if tooltipPanel.isVisible { tooltipPanel.orderOut(nil) }
  }
}

// MARK: - Non-Activating Panel & First-Mouse Hosting

@MainActor
final class NonActivatingPanel: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }

  init(levelOffset: Int) {
    super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    isReleasedWhenClosed = false
    isFloatingPanel = true
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    hidesOnDeactivate = false
    animationBehavior = .none
    level = NSWindow.Level(NSWindow.Level.floating.rawValue + levelOffset)
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
  }

  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }
}

// MARK: - View Model & Actions

@MainActor
private struct ToolbarActions {
  var onPeekChange: (Bool) -> Void = { _ in }
  var onAdjust: () -> Void = {}
  var onDetectSubtitles: () -> Void = {}
  var onToggleStyle: () -> Void = {}
  var onClose: () -> Void = {}
  var onRedraw: () -> Void = {}
  var onResetDefault: () -> Void = {}
  var onDone: () -> Void = {}
  var onStyleChange: (BlurStyle) -> Void = { _ in }
  var onStrengthChange: (BlurStrength) -> Void = { _ in }
  var onTooltipHover: (Int, String?, CGRect?) -> Void = { _, _, _ in }
  var onStyleButtonFrame: (CGRect) -> Void = { _ in }
  var onPeekButtonFrame: (CGRect) -> Void = { _ in }
  var onFirstGroupFrame: (CGRect) -> Void = { _ in }
}

@MainActor
@Observable
private final class ToolbarViewModel {
  var mode: ToolbarPanel.Mode = .hover
  @ObservationIgnored var popoverMotion: ToolbarMotion
  var isPresented = false
  var isPeeking = false
  var isStylePopoverOpen = false
  var popoverOpensBelow = false
  var style: BlurStyle
  var strength: BlurStrength
  var tooltipText: String?
  var adjustNotice: String?
  var reduceMotion = false
  var reduceTransparency = false

  @ObservationIgnored var styleButtonLocalRect: CGRect?
  @ObservationIgnored var peekButtonLocalRect: CGRect?
  @ObservationIgnored var firstGroupLocalRect: CGRect?
  @ObservationIgnored var actions = ToolbarActions()

  init(style: BlurStyle, strength: BlurStrength, timing: ToolbarMotionTiming) {
    self.style = style
    self.strength = strength
    popoverMotion = ToolbarMotion(.popover, timing: timing)
    refreshAccessibility()
  }

  @ObservationIgnored var accessibilityForCheck: (motion: Bool, transparency: Bool)?
  func refreshAccessibility() {
    if let accessibilityForCheck {
      reduceMotion = accessibilityForCheck.motion
      reduceTransparency = accessibilityForCheck.transparency
      return
    }
    reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
  }

  var effectiveStyle: BlurStyle {
    let hasGlass = if #available(macOS 26, *) { true } else { false }
    return style.available(glass: hasGlass, gaussian: PrivateGaussian.isAvailable)
  }

  var availableStyles: [BlurStyle] {
    var result: [BlurStyle] = []
    if #available(macOS 26, *) { result.append(.glass) }
    if PrivateGaussian.isAvailable { result.append(.gaussian) }
    result.append(.solid)
    return result
  }

  var usesAdaptiveGlass: Bool {
    if reduceTransparency { return false }
    if #available(macOS 26, *) { return true }
    return false
  }
}

// MARK: - Toolbar SwiftUI Content

/// Flipped so content offsets use the same downward y as `Core`.
private final class MotionContainerView: NSView {
  override var isFlipped: Bool { true }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
  }

  required init?(coder: NSCoder) { nil }
}

/// One toolbar's three capsules, each in its own window.
/// A window is placed once per layout, wide enough for its capsule's whole path. Frames only move the SwiftUI content
/// inside it, which Core Animation draws at fractional positions. Moving the windows themselves snapped them to whole
/// points and occasionally blocked the main thread on WindowServer.
@MainActor
private final class ToolbarRow {
  let mode: ToolbarPanel.Mode
  let windows = (0..<3).map { _ in NonActivatingPanel(levelOffset: 2) }
  private var hosts: [NSView] = []
  private var indices = 0..<3
  var panels: [NonActivatingPanel] { Array(windows[indices]) }
  var contents: [NSView] { Array(hosts[indices]) }
  var width = 0.0
  var origins = [0.0, 0, 0]
  private var widths = [0.0, 0, 0]
  private var travels = [0.0, 0, 0]
  private var placed: ToolbarLayout?
  var layout: ToolbarLayout?
  var motions: [ToolbarMotion]
  var preparing = false
  var presented = false
  var settled: Bool { motions.allSatisfy(\.isSettled) }

  init(mode: ToolbarPanel.Mode, timing: ToolbarMotionTiming) {
    self.mode = mode
    motions = Array(repeating: ToolbarMotion(timing: timing), count: 3)
  }

  func install(_ host: NSView, at index: Int) {
    let container = MotionContainerView()
    container.addSubview(host)
    windows[index].contentView = container
    hosts.append(host)
  }

  /// The capsule in `slot`, whether or not the row shows it. `contents` only lists the visible ones.
  func host(at slot: Int) -> NSView { hosts[slot] }

  func setTiming(_ timing: ToolbarMotionTiming) {
    for i in motions.indices { motions[i].timing = timing }
  }

  func measure(hasNotice: Bool) {
    indices = mode == .adjust && !hasNotice ? 1..<3 : 0..<3
    if !indices.contains(0) { windows[0].orderOut(nil) }
    width = 0
    for i in indices {
      let host = hosts[i]
      host.layoutSubtreeIfNeeded()
      widths[i] = (host.fittingSize.width - ToolbarPanel.horizontalBleed * 2).rounded(.up)
      host.setFrameSize(
        NSSize(width: widths[i] + ToolbarPanel.horizontalBleed * 2, height: ToolbarLayout.toolbarHeight + ToolbarPanel.verticalBleed * 2))
      origins[i] = width
      width += widths[i] + 8
    }
    width -= 8
    placed = nil
  }

  var restingFrames: [Rect] {
    guard let layout else { return [] }
    return indices.map { resting($0, in: layout) }
  }

  /// The middle capsule's axis, or the middle of a two-capsule row.
  private func pivotX(in layout: ToolbarLayout) -> Double {
    layout.frame.x.rounded() + (indices.count == 3 ? origins[1] + widths[1] / 2 : width / 2)
  }

  private func resting(_ i: Int, in layout: ToolbarLayout) -> Rect {
    Rect(x: (layout.frame.x + origins[i]).rounded(), y: layout.frame.y.rounded(), width: widths[i], height: layout.frame.height)
  }

  private func place(_ layout: ToolbarLayout) {
    placed = layout
    for i in indices {
      let rest = resting(i, in: layout)
      travels[i] = ToolbarMotion.horizontalTravel(resting: rest, pivotX: pivotX(in: layout)).rounded(.up)
      let margin = ToolbarPanel.horizontalBleed + travels[i]
      let target = rest.appKit.insetBy(dx: -margin, dy: -ToolbarPanel.verticalBleed)
      if windows[i].frame != target { windows[i].setFrame(target, display: false) }
    }
  }

  func render(dim: Double, dimSettled: Bool) {
    guard let layout else { return }
    if !preparing && !presented && motions.allSatisfy({ $0.opacity == 0 }) {
      for window in windows where window.isVisible { window.orderOut(nil) }
      present(false, immediate: true)
      self.layout = nil
      return
    }
    if placed != layout { place(layout) }
    let pivotX = pivotX(in: layout)
    for i in indices {
      let window = windows[i]
      let motion = motions[i]
      let rest = resting(i, in: layout)
      let dx = preparing ? 0 : max(-travels[i], min(travels[i], motion.offsetX(resting: rest, pivotX: pivotX)))
      let dy = preparing ? 0 : motion.offsetY(side: layout.side)
      let origin = NSPoint(x: travels[i] + dx, y: dy)
      if hosts[i].frame.origin != origin { hosts[i].setFrameOrigin(origin) }
      // One alpha step keeps backdrop adaptation live but stays below the hit threshold.
      // Toggling ignoresMouseEvents back to false makes the transparent margins intercept clicks.
      let alpha = preparing ? 1.0 / 255 : motion.opacity * (i == 0 ? 1 : dim)
      let exact = preparing || (motion.isSettled && (i == 0 || dimSettled))
      // Steps below a quarter of an 8-bit level are invisible; rest values are always written exactly.
      if window.alphaValue != alpha && (exact || alpha == 0 || abs(window.alphaValue - alpha) >= 0.001) {
        window.alphaValue = alpha
      }
      if !window.isVisible { window.orderFrontRegardless() }
    }
  }

  func present(_ visible: Bool, swapping: Bool = false, immediate: Bool) {
    presented = visible
    for i in motions.indices {
      motions[i].present(visible, index: max(0, i - indices.lowerBound), swapping: swapping, immediate: immediate)
    }
  }
}

private struct ToolbarContentView: View {
  @Bindable var model: ToolbarViewModel
  let mode: ToolbarPanel.Mode
  let index: Int

  var body: some View {
    Group {
      if mode == .hover { hoverGroups } else { adjustGroups }
    }
    .padding(4)
    .frame(height: 44)
    .modifier(SurfaceChromeModifier(cornerRadius: 22, reduceTransparency: model.reduceTransparency))
    .background(ToolbarLocalFrameReader { if mode == .hover && index == 0 { model.actions.onFirstGroupFrame($0) } })
    .allowsHitTesting(model.isPresented && model.mode == mode)
    .coordinateSpace(name: "toolbar")
    .padding(.horizontal, ToolbarPanel.horizontalBleed)
    .padding(.vertical, ToolbarPanel.verticalBleed)
    .fixedSize()
  }

  @ViewBuilder
  private var hoverGroups: some View {
    // Group 1: Hold to Peek
    if index == 0 {
      HoldToPeekButton(
        isActive: model.isPeeking,
        usesAdaptiveGlass: model.usesAdaptiveGlass,
        onPeekChange: { model.actions.onPeekChange($0) },
        onLocalRect: { model.actions.onPeekButtonFrame($0) }
      )
    }

    // Group 2: Adjust Position + Rescan Subtitles + Style
    if index == 1 {
      HStack(spacing: 4) {
        ToolbarIconButton(
          symbol: "arrow.up.and.down.and.arrow.left.and.right",
          title: String(localized: "Adjust Position"),
          isSelected: false,
          usesAdaptiveGlass: model.usesAdaptiveGlass,
          action: { model.actions.onAdjust() },
          onHoverRect: { title, rect in model.actions.onTooltipHover(index, title, rect) }
        )
        ToolbarIconButton(
          symbol: "text.viewfinder",
          title: String(localized: "Rescan Subtitles"),
          isSelected: false,
          usesAdaptiveGlass: model.usesAdaptiveGlass,
          action: { model.actions.onDetectSubtitles() },
          onHoverRect: { title, rect in model.actions.onTooltipHover(index, title, rect) }
        )
        ToolbarIconButton(
          symbol: "slider.horizontal.3",
          title: String(localized: "Style"),
          isSelected: model.isStylePopoverOpen,
          usesAdaptiveGlass: model.usesAdaptiveGlass,
          action: { model.actions.onToggleStyle() },
          onHoverRect: { title, rect in model.actions.onTooltipHover(index, title, rect) },
          onLocalRect: { model.actions.onStyleButtonFrame($0) }
        )
      }
    }

    // Group 3: Close (hides blur for this app, preserving position)
    if index == 2 {
      ToolbarIconButton(
        symbol: "xmark",
        title: String(localized: "Close"),
        isSelected: false,
        usesAdaptiveGlass: model.usesAdaptiveGlass,
        action: { model.actions.onClose() },
        onHoverRect: { title, rect in model.actions.onTooltipHover(index, title, rect) }
      )
    }
  }

  @ViewBuilder
  private var adjustGroups: some View {
    if index == 0, let notice = model.adjustNotice {
      Text(notice)
        .font(.system(size: 13, weight: .regular))
        .fixedSize()
        .padding(.horizontal, 12)
    }

    if index == 1 {
      HStack(spacing: 4) {
        ToolbarIconButton(
          symbol: "rectangle.dashed",
          title: String(localized: "Redraw Area"),
          isSelected: false,
          usesAdaptiveGlass: model.usesAdaptiveGlass,
          action: { model.actions.onRedraw() },
          onHoverRect: { title, rect in model.actions.onTooltipHover(index, title, rect) }
        )
        ToolbarIconButton(
          symbol: "arrow.counterclockwise",
          title: String(localized: "Reset to Default"),
          isSelected: false,
          usesAdaptiveGlass: model.usesAdaptiveGlass,
          action: { model.actions.onResetDefault() },
          onHoverRect: { title, rect in model.actions.onTooltipHover(index, title, rect) }
        )
      }
    }

    if index == 2 {
      Button {
        model.actions.onDone()
      } label: {
        Text("Done")
          .font(.system(size: 13, weight: .medium))
          .foregroundStyle(.white)
          .padding(.horizontal, 16)
          .frame(height: 36)
          .background(Capsule().fill(Color(red: 0.04, green: 0.435, blue: 0.88)))
      }
      .buttonStyle(.plain)
      .accessibilityLabel(Text("Done"))
    }
  }
}

/// Applies macOS 26 `.regular` Liquid Glass (adaptive to bright/dark video),
/// dark high-contrast fallback on macOS 14–15, or opaque surface when Reduce Transparency is enabled.
private struct SurfaceChromeModifier: ViewModifier {
  let cornerRadius: Double
  let reduceTransparency: Bool

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    if reduceTransparency {
      content
        .foregroundStyle(.white)
        .background(shape.fill(Color(white: 0.14)))
        .overlay(shape.stroke(Color.white.opacity(0.26), lineWidth: 0.75))
        .shadow(color: .black.opacity(0.38), radius: 8, y: 3)
    } else if #available(macOS 26, *) {
      content
        .foregroundStyle(.primary)
        .glassEffect(.regular, in: shape)
    } else {
      content
        .foregroundStyle(.white)
        .background(shape.fill(Color(white: 0.15, opacity: 0.84)))
        .overlay(shape.stroke(Color.white.opacity(0.24), lineWidth: 0.5))
        .overlay(shape.inset(by: -0.5).stroke(Color.black.opacity(0.45), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.34), radius: 10, y: 4)
    }
  }
}

private struct HoldToPeekButton: View {
  let isActive: Bool
  let usesAdaptiveGlass: Bool
  let onPeekChange: (Bool) -> Void
  let onLocalRect: (CGRect) -> Void

  @State private var isHovering = false
  @State private var isPressing = false

  private var hoverFill: Color {
    usesAdaptiveGlass ? Color.primary.opacity(0.10) : Color.white.opacity(0.16)
  }

  var body: some View {
    HStack(spacing: 7) {
      Image(systemName: "eye")
        .font(.system(size: 17, weight: .regular))
      Text("Hold to Peek")
        .font(.system(size: 13, weight: .regular))
        .fixedSize()
    }
    .padding(.leading, 11)
    .padding(.trailing, 14)
    .frame(height: 36)
    .background(Capsule().fill(isHovering || isActive ? hoverFill : .clear))
    .background(ToolbarLocalFrameReader(onUpdate: onLocalRect))
    .contentShape(Capsule())
    .onHover { isHovering = $0 }
    .gesture(
      DragGesture(minimumDistance: 0)
        .onChanged { _ in
          guard !isPressing else { return }
          isPressing = true
          onPeekChange(true)
        }
        .onEnded { _ in
          guard isPressing else { return }
          isPressing = false
          onPeekChange(false)
        }
    )
    .onDisappear {
      if isPressing {
        isPressing = false
        onPeekChange(false)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text("Hold to Peek"))
    .accessibilityAddTraits(.isButton)
    .accessibilityAction {
      onPeekChange(!isActive)
    }
  }
}

private struct ToolbarIconButton: View {
  let symbol: String
  let title: String
  let isSelected: Bool
  let usesAdaptiveGlass: Bool
  let action: () -> Void
  let onHoverRect: (String?, CGRect?) -> Void
  var onLocalRect: ((CGRect) -> Void)?

  @State private var isHovering = false
  @State private var localRect: CGRect?

  private var hoverFill: Color {
    usesAdaptiveGlass ? Color.primary.opacity(0.10) : Color.white.opacity(0.16)
  }

  var body: some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 17, weight: .regular))
        .frame(width: 36, height: 36)
        .background(Circle().fill(isHovering || isSelected ? hoverFill : .clear))
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .background(
      ToolbarLocalFrameReader { rect in
        localRect = rect
        onLocalRect?(rect)
      }
    )
    .onHover { hovering in
      isHovering = hovering
      onHoverRect(hovering ? title : nil, hovering ? localRect : nil)
    }
    .accessibilityLabel(Text(title))
  }
}

/// Measures the control inside its own capsule, excluding window margins.
private struct ToolbarLocalFrameReader: View {
  let onUpdate: (CGRect) -> Void

  var body: some View {
    GeometryReader { proxy in
      let frame = proxy.frame(in: .named("toolbar"))
      Color.clear
        .onAppear { onUpdate(frame) }
        .onChange(of: frame) { _, next in onUpdate(next) }
    }
  }
}

// MARK: - Style Popover View

private struct StylePopoverView: View {
  @Bindable var model: ToolbarViewModel

  private var strengthIndexBinding: Binding<Double> {
    Binding(
      get: { Double(BlurStrength.allCases.firstIndex(of: model.strength) ?? 1) },
      set: { raw in
        let idx = max(0, min(BlurStrength.allCases.count - 1, Int(raw.rounded())))
        let next = BlurStrength.allCases[idx]
        if next != model.strength {
          model.actions.onStrengthChange(next)
        }
      }
    )
  }

  private var strengthLabel: String {
    switch model.strength {
    case .light: String(localized: "Light")
    case .medium: String(localized: "Medium")
    case .strong: String(localized: "Strong")
    }
  }

  var body: some View {
    popoverCard
      .allowsHitTesting(model.isStylePopoverOpen)
      .padding(ToolbarPanel.popoverBleed)
  }

  @ViewBuilder
  private var popoverCard: some View {
    let showSlider = model.effectiveStyle == .gaussian
    VStack(alignment: .leading, spacing: 10) {
      if showSlider {
        HStack {
          Text("Blur Strength")
            .font(.system(size: 13, weight: .medium))
          Spacer()
          Text(strengthLabel)
            .font(.system(size: 12, weight: .regular))
            .opacity(0.75)
        }
        Slider(value: strengthIndexBinding, in: 0...Double(BlurStrength.allCases.count - 1), step: 1)
          .controlSize(.small)
          .accessibilityLabel(Text("Blur Strength"))
          .accessibilityValue(Text(strengthLabel))
      } else {
        Text("Style")
          .font(.system(size: 13, weight: .medium))
      }

      HStack(spacing: 2) {
        ForEach(model.availableStyles, id: \.self) { candidate in
          let selected = model.effectiveStyle == candidate
          Button {
            model.actions.onStyleChange(candidate)
          } label: {
            Text(styleTitle(candidate))
              .font(.system(size: 11.5, weight: selected ? .medium : .regular))
              .lineLimit(1)
              .fixedSize(horizontal: true, vertical: false)
              .padding(.horizontal, 8)
              .frame(minHeight: 26)
              .frame(maxWidth: .infinity)
              .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                  .fill(selected ? selectedSegmentFill : .clear)
              )
              .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
          }
          .buttonStyle(.plain)
          .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        }
      }
      .padding(2)
      .background(
        RoundedRectangle(cornerRadius: 15, style: .continuous)
          .fill(segmentTrackFill)
      )
    }
    .padding(.vertical, 14)
    .padding(.horizontal, 16)
    .frame(width: 256, height: showSlider ? 128 : 82, alignment: .center)
    .modifier(SurfaceChromeModifier(cornerRadius: 22, reduceTransparency: model.reduceTransparency))
  }

  private var segmentTrackFill: Color {
    model.usesAdaptiveGlass ? Color.primary.opacity(0.09) : Color.white.opacity(0.14)
  }

  private var selectedSegmentFill: Color {
    model.usesAdaptiveGlass ? Color.primary.opacity(0.18) : Color.white.opacity(0.28)
  }

  private func styleTitle(_ style: BlurStyle) -> String {
    switch style {
    case .glass: String(localized: "Glass")
    case .gaussian: String(localized: "Gaussian Blur")
    case .solid: String(localized: "Solid Black")
    }
  }
}

// MARK: - Tooltip View

private struct TooltipContentView: View {
  @Bindable var model: ToolbarViewModel

  var body: some View {
    Text(model.tooltipText ?? "")
      .font(.system(size: 12, weight: .regular))
      .foregroundStyle(.white)
      .padding(.horizontal, 9)
      .padding(.vertical, 4)
      .background(
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .fill(Color(white: 0.14, opacity: model.reduceTransparency ? 1.0 : 0.90))
      )
      .overlay(
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .stroke(Color.white.opacity(0.18), lineWidth: 0.5)
      )
      .fixedSize()
  }
}
