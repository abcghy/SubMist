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

  private static let horizontalBleed = 14.0
  private static let verticalBleed = 26.0
  private static let popoverWidth = 256.0
  private static let popoverGaussianHeight = 128.0
  private static let popoverCompactHeight = 82.0
  private static let popoverBleed = 16.0
  private static let tooltipDelay = 0.60

  let panel: NonActivatingPanel
  let popoverPanel: NonActivatingPanel
  private let tooltipPanel: NonActivatingPanel

  private let model: ToolbarViewModel
  private let callbacks: Callbacks
  private var toolbarHost: FirstMouseHostingView<ToolbarContentView>!
  private var measuredWidthByMode: [Mode: Double] = [:]
  private var isHoldingOwnPeekButton = false
  private var hideWorkItem: DispatchWorkItem?
  private var popoverHideWorkItem: DispatchWorkItem?
  private var tooltipWorkItem: DispatchWorkItem?
  private var lastBar: Rect?
  private var lastScreen: Rect?
  private var lastPlayerBounds: Rect?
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
    var ids: Set<Int> = [panel.windowNumber, popoverPanel.windowNumber, tooltipPanel.windowNumber]
    ids.remove(-1)
    return ids
  }

  init(style: BlurStyle, strength: BlurStrength, callbacks: Callbacks) {
    self.callbacks = callbacks
    self.model = ToolbarViewModel(style: style, strength: strength)

    panel = NonActivatingPanel(levelOffset: 2)
    popoverPanel = NonActivatingPanel(levelOffset: 3)
    tooltipPanel = NonActivatingPanel(levelOffset: 4)
    tooltipPanel.ignoresMouseEvents = true

    model.actions = ToolbarActions(
      onPeekChange: { [weak self] peeking in
        guard let self, peeking != isHoldingOwnPeekButton else { return }
        isHoldingOwnPeekButton = peeking
        if peeking && model.isStylePopoverOpen {
          setStylePopoverOpen(false)
        }
        hideTooltip()
        model.isPeeking = peeking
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
      onTooltipHover: { [weak self] title, localRect in
        guard let self else { return }
        let screenRect = localRect.flatMap { rect in
          self.placement.map {
            Rect(x: $0.frame.x + rect.minX, y: $0.frame.y + rect.minY, width: rect.width, height: rect.height)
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
      },
      onContentSize: { [weak self] size in
        self?.handleContentSize(size)
      }
    )

    toolbarHost = FirstMouseHostingView(rootView: ToolbarContentView(model: model))
    toolbarHost.sizingOptions = []
    panel.contentView = toolbarHost

    let popoverHost = FirstMouseHostingView(rootView: StylePopoverView(model: model))
    popoverHost.sizingOptions = []
    popoverPanel.contentView = popoverHost

    let tooltipHost = NSHostingView(rootView: TooltipContentView(model: model))
    tooltipPanel.contentView = tooltipHost
  }

  /// Synchronizes shared style/strength and accessibility state from `BlurManager`.
  func sync(style: BlurStyle, strength: BlurStrength, isPeeking: Bool) {
    let styleChanged = model.style != style
    model.style = style
    model.strength = strength
    model.isPeeking = isPeeking
    model.refreshAccessibility()
    if styleChanged && model.isStylePopoverOpen {
      repositionPopover()
    }
  }

  /// Shows or repositions the toolbar for `mode` around `bar` within `screen`.
  func show(mode: Mode, bar: Rect, screen: Rect, playerBounds: Rect?, anchorX: Double?, adjustNotice: String? = nil) {
    hideWorkItem?.cancel()
    hideWorkItem = nil
    model.refreshAccessibility()

    let modeChanged = model.mode != mode
    let noticeChanged = mode == .adjust && model.adjustNotice != adjustNotice
    if modeChanged || noticeChanged {
      setStylePopoverOpen(false)
      hideTooltip()
      model.mode = mode
      model.adjustNotice = mode == .adjust ? adjustNotice : nil
      if noticeChanged { measuredWidthByMode.removeValue(forKey: .adjust) }
      // On macOS 14–15, `@Observable` updates are deferred until the next layout pass; reassigning `rootView`
      // forces `NSHostingView` to rebuild its layout tree synchronously before `fittingSize` is queried.
      toolbarHost.rootView = ToolbarContentView(model: model)
    }

    lastBar = bar
    lastScreen = screen
    lastPlayerBounds = playerBounds
    lastAnchorX = anchorX

    let measured = measuredToolbarSize(for: mode)
    applyLayout(bar: bar, size: measured, screen: screen, playerBounds: playerBounds, anchorX: anchorX)
    // Never explicitly set `ignoresMouseEvents = false`: doing so disables WindowServer's alpha hit-testing
    // on transparent pixels, which would intercept video clicks and block the top adjust handle.
    if !panel.isVisible {
      panel.orderFrontRegardless()
    }
    if !model.isPresented {
      model.isPresented = true
    }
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
    guard model.isPresented || panel.isVisible else { return }
    hideWorkItem?.cancel()
    hideWorkItem = nil
    model.isPresented = false

    let reducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    if immediate || reducedMotion {
      panel.orderOut(nil)
      placement = nil
      return
    }
    let work = DispatchWorkItem { [weak self] in
      guard let self, !self.model.isPresented else { return }
      self.panel.orderOut(nil)
      self.placement = nil
    }
    hideWorkItem = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
  }

  /// Opens or closes the anchored style popover.
  func setStylePopoverOpen(_ open: Bool, immediate: Bool = false) {
    guard open != model.isStylePopoverOpen || (!open && popoverPanel.isVisible) else { return }
    popoverHideWorkItem?.cancel()
    popoverHideWorkItem = nil

    if open {
      guard model.isPresented, model.mode == .hover else { return }
      model.refreshAccessibility()
      model.isStylePopoverOpen = true
      repositionPopover()
      if !popoverPanel.isVisible {
        popoverPanel.orderFrontRegardless()
      }
      callbacks.onPopoverVisibilityChange(true)
    } else {
      model.isStylePopoverOpen = false
      callbacks.onPopoverVisibilityChange(false)
      let reducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      if immediate || reducedMotion {
        popoverPanel.orderOut(nil)
        popoverPlacementFrame = nil
      } else {
        let work = DispatchWorkItem { [weak self] in
          guard let self, !self.model.isStylePopoverOpen else { return }
          self.popoverPanel.orderOut(nil)
          self.popoverPlacementFrame = nil
        }
        popoverHideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.24, execute: work)
      }
    }
  }

  /// Exposes the screen-coordinate rectangle of a button group for automated checks.
  func triggerStylePopoverForCheck(_ open: Bool) {
    setStylePopoverOpen(open)
  }

  private func measuredToolbarSize(for mode: Mode) -> Size {
    if let cached = measuredWidthByMode[mode] {
      return Size(width: cached, height: ToolbarLayout.toolbarHeight)
    }
    toolbarHost.layoutSubtreeIfNeeded()
    let fit = toolbarHost.fittingSize
    let width = max(120, fit.width - Self.horizontalBleed * 2)
    return Size(width: width.rounded(.up), height: ToolbarLayout.toolbarHeight)
  }

  private func applyLayout(bar: Rect, size: Size, screen: Rect, playerBounds: Rect?, anchorX: Double?) {
    let computed = ToolbarLayout.compute(
      bar: bar, toolbarSize: size, screen: screen, playerBounds: playerBounds, anchorX: anchorX)
    placement = computed
    model.side = computed.side

    let windowFrame = computed.frame.appKit.insetBy(dx: -Self.horizontalBleed, dy: -Self.verticalBleed)
    if panel.frame != windowFrame {
      panel.setFrame(windowFrame, display: true)
    }
  }

  private func handleContentSize(_ size: CGSize) {
    let width = Double(size.width).rounded(.up)
    guard width >= 100 else { return }
    measuredWidthByMode[model.mode] = width
    guard model.isPresented, let bar = lastBar, let screen = lastScreen else { return }
    let needsUpdate = placement.map { abs($0.frame.width - width) >= 1 } ?? true
    let panelDrift = abs(Double(panel.frame.width) - (width + Self.horizontalBleed * 2)) >= 1
    guard needsUpdate || panelDrift else { return }
    applyLayout(
      bar: bar, size: Size(width: width, height: ToolbarLayout.toolbarHeight), screen: screen, playerBounds: lastPlayerBounds,
      anchorX: lastAnchorX)
    if model.isStylePopoverOpen {
      repositionPopover()
    }
  }

  private func repositionPopover() {
    guard model.isStylePopoverOpen, let placement, let screen = lastScreen else { return }
    let hasGlass = if #available(macOS 26, *) { true } else { false }
    let effective = model.style.available(glass: hasGlass, gaussian: PrivateGaussian.isAvailable)
    let height = effective == .gaussian ? Self.popoverGaussianHeight : Self.popoverCompactHeight
    let size = Size(width: Self.popoverWidth, height: height)
    let styleCenterX: Double =
      if let local = model.styleButtonLocalRect {
        placement.frame.x + local.midX
      } else {
        placement.frame.midX
      }
    let result = ToolbarLayout.popoverFrame(
      size: size, toolbar: placement, anchorButtonCenterX: styleCenterX, screen: screen)
    popoverPlacementFrame = result.frame
    model.popoverOpensBelow = result.opensBelow
    model.popoverAnchorFraction = max(0.1, min(0.9, (styleCenterX - result.frame.x) / max(1, result.frame.width)))

    let windowFrame = result.frame.appKit.insetBy(dx: -Self.popoverBleed, dy: -Self.popoverBleed)
    if popoverPanel.frame != windowFrame {
      popoverPanel.setFrame(windowFrame, display: true)
    }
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
  var onTooltipHover: (String?, CGRect?) -> Void = { _, _ in }
  var onStyleButtonFrame: (CGRect) -> Void = { _ in }
  var onPeekButtonFrame: (CGRect) -> Void = { _ in }
  var onFirstGroupFrame: (CGRect) -> Void = { _ in }
  var onContentSize: (CGSize) -> Void = { _ in }
}

@MainActor
@Observable
private final class ToolbarViewModel {
  var mode: ToolbarPanel.Mode = .hover
  var side: ToolbarSide = .above
  var isPresented = false
  var isPeeking = false
  var isStylePopoverOpen = false
  var popoverOpensBelow = false
  var popoverAnchorFraction = 0.5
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

  init(style: BlurStyle, strength: BlurStrength) {
    self.style = style
    self.strength = strength
    refreshAccessibility()
  }

  func refreshAccessibility() {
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

private struct ToolbarContentView: View {
  @Bindable var model: ToolbarViewModel

  var body: some View {
    Group {
      if #available(macOS 26, *), model.usesAdaptiveGlass {
        GlassEffectContainer(spacing: 8) {
          pillGroups
        }
      } else {
        pillGroups
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 26)
    .allowsHitTesting(model.isPresented)
    .fixedSize()
  }

  @ViewBuilder
  private var pillGroups: some View {
    HStack(spacing: 8) {
      if model.mode == .hover {
        hoverGroups
      } else {
        adjustGroups
      }
    }
    .coordinateSpace(name: "toolbar")
    .background(ToolbarLocalFrameReader { model.actions.onContentSize($0.size) })
  }

  @ViewBuilder
  private var hoverGroups: some View {
    // Group 1: Hold to Peek
    ToolbarGroupCapsule(
      index: 0, isPresented: model.isPresented, side: model.side, dimmed: false,
      reduceMotion: model.reduceMotion, reduceTransparency: model.reduceTransparency
    ) {
      HoldToPeekButton(
        isActive: model.isPeeking,
        usesAdaptiveGlass: model.usesAdaptiveGlass,
        onPeekChange: { model.actions.onPeekChange($0) },
        onLocalRect: { model.actions.onPeekButtonFrame($0) }
      )
    }
    .background(ToolbarLocalFrameReader { model.actions.onFirstGroupFrame($0) })

    // Group 2: Adjust Position + Rescan Subtitles + Style
    ToolbarGroupCapsule(
      index: 1, isPresented: model.isPresented, side: model.side, dimmed: model.isPeeking,
      reduceMotion: model.reduceMotion, reduceTransparency: model.reduceTransparency
    ) {
      HStack(spacing: 4) {
        ToolbarIconButton(
          symbol: "arrow.up.and.down.and.arrow.left.and.right",
          title: String(localized: "Adjust Position"),
          isSelected: false,
          usesAdaptiveGlass: model.usesAdaptiveGlass,
          action: { model.actions.onAdjust() },
          onHoverRect: { title, rect in model.actions.onTooltipHover(title, rect) }
        )
        ToolbarIconButton(
          symbol: "text.viewfinder",
          title: String(localized: "Rescan Subtitles"),
          isSelected: false,
          usesAdaptiveGlass: model.usesAdaptiveGlass,
          action: { model.actions.onDetectSubtitles() },
          onHoverRect: { title, rect in model.actions.onTooltipHover(title, rect) }
        )
        ToolbarIconButton(
          symbol: "slider.horizontal.3",
          title: String(localized: "Style"),
          isSelected: model.isStylePopoverOpen,
          usesAdaptiveGlass: model.usesAdaptiveGlass,
          action: { model.actions.onToggleStyle() },
          onHoverRect: { title, rect in model.actions.onTooltipHover(title, rect) },
          onLocalRect: { model.actions.onStyleButtonFrame($0) }
        )
      }
    }

    // Group 3: Close (hides blur for this app, preserving position)
    ToolbarGroupCapsule(
      index: 2, isPresented: model.isPresented, side: model.side, dimmed: model.isPeeking,
      reduceMotion: model.reduceMotion, reduceTransparency: model.reduceTransparency
    ) {
      ToolbarIconButton(
        symbol: "xmark",
        title: String(localized: "Close"),
        isSelected: false,
        usesAdaptiveGlass: model.usesAdaptiveGlass,
        action: { model.actions.onClose() },
        onHoverRect: { title, rect in model.actions.onTooltipHover(title, rect) }
      )
    }
  }

  @ViewBuilder
  private var adjustGroups: some View {
    if let notice = model.adjustNotice {
      ToolbarGroupCapsule(
        index: 0, isPresented: model.isPresented, side: model.side, dimmed: false,
        reduceMotion: model.reduceMotion, reduceTransparency: model.reduceTransparency
      ) {
        Text(notice)
          .font(.system(size: 13, weight: .regular))
          .fixedSize()
          .padding(.horizontal, 12)
      }
    }

    ToolbarGroupCapsule(
      index: model.adjustNotice == nil ? 0 : 1, isPresented: model.isPresented, side: model.side, dimmed: false,
      reduceMotion: model.reduceMotion, reduceTransparency: model.reduceTransparency
    ) {
      HStack(spacing: 4) {
        ToolbarIconButton(
          symbol: "rectangle.dashed",
          title: String(localized: "Redraw Area"),
          isSelected: false,
          usesAdaptiveGlass: model.usesAdaptiveGlass,
          action: { model.actions.onRedraw() },
          onHoverRect: { title, rect in model.actions.onTooltipHover(title, rect) }
        )
        ToolbarIconButton(
          symbol: "arrow.counterclockwise",
          title: String(localized: "Reset to Default"),
          isSelected: false,
          usesAdaptiveGlass: model.usesAdaptiveGlass,
          action: { model.actions.onResetDefault() },
          onHoverRect: { title, rect in model.actions.onTooltipHover(title, rect) }
        )
      }
    }

    ToolbarGroupCapsule(
      index: model.adjustNotice == nil ? 1 : 2, isPresented: model.isPresented, side: model.side, dimmed: false,
      reduceMotion: model.reduceMotion, reduceTransparency: model.reduceTransparency
    ) {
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
      .buttonStyle(PressScaleButtonStyle(reduceMotion: model.reduceMotion))
      .accessibilityLabel(Text("Done"))
    }
  }
}

private struct ToolbarGroupCapsule<Content: View>: View {
  let index: Int
  let isPresented: Bool
  let side: ToolbarSide
  let dimmed: Bool
  let reduceMotion: Bool
  let reduceTransparency: Bool
  @ViewBuilder let content: () -> Content

  private var slideOffsetY: Double {
    guard !isPresented && !reduceMotion else { return 0 }
    switch side {
    case .above: return 24
    case .below: return -24
    case .inside: return 0
    }
  }

  private var transitionAnimation: Animation? {
    guard !reduceMotion else { return nil }
    if isPresented {
      return .spring(duration: 0.42, bounce: 0.20).delay(Double(index) * 0.025)
    }
    return .smooth(duration: 0.26)
  }

  private var dimAnimation: Animation? {
    reduceMotion ? nil : .smooth(duration: 0.20)
  }

  var body: some View {
    content()
      .padding(4)
      .frame(height: 44)
      .modifier(SurfaceChromeModifier(cornerRadius: 22, reduceTransparency: reduceTransparency))
      .scaleEffect(isPresented || reduceMotion ? 1.0 : 0.9)
      .offset(y: slideOffsetY)
      .opacity(isPresented ? (dimmed ? 0.35 : 1.0) : 0.0)
      .animation(transitionAnimation, value: isPresented)
      .animation(dimAnimation, value: dimmed)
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
    .scaleEffect(isPressing ? 0.96 : 1.0)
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
    .buttonStyle(PressScaleButtonStyle(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion))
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

private struct PressScaleButtonStyle: ButtonStyle {
  let reduceMotion: Bool

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .scaleEffect(!reduceMotion && configuration.isPressed ? 0.94 : 1.0)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
  }
}

/// Measures a control's resting frame inside the `"toolbar"` coordinate space (unaffected by slide-in offset or scale).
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

  private var anchorPoint: UnitPoint {
    UnitPoint(x: model.popoverAnchorFraction, y: model.popoverOpensBelow ? 0 : 1)
  }

  private var popoverAnimation: Animation? {
    guard !model.reduceMotion else { return nil }
    if model.isStylePopoverOpen {
      return .spring(duration: 0.36, bounce: 0.16)
    }
    return .smooth(duration: 0.22)
  }

  var body: some View {
    Group {
      if #available(macOS 26, *), model.usesAdaptiveGlass {
        GlassEffectContainer {
          popoverCard
        }
      } else {
        popoverCard
      }
    }
    .allowsHitTesting(model.isStylePopoverOpen)
    .padding(16)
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
    .scaleEffect(model.isStylePopoverOpen || model.reduceMotion ? 1.0 : 0.6, anchor: anchorPoint)
    .offset(y: model.isStylePopoverOpen || model.reduceMotion ? 0 : (model.popoverOpensBelow ? -10 : 10))
    .opacity(model.isStylePopoverOpen ? 1.0 : 0.0)
    .animation(popoverAnimation, value: model.isStylePopoverOpen)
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
