import AppKit
import SubMistCore

/// The blur itself. Mouse events always go through it to the video, and it never takes keyboard focus.
@MainActor
final class BlurPanel: NSPanel {
  private struct Look: Equatable {
    var style: BlurStyle
    var radius: Double
    var adjustRadius: Double
  }

  /// Avoids a retain cycle because `CADisplayLink` strongly holds its target until invalidated.
  @MainActor
  private final class DisplayLinkProxy: NSObject {
    weak var panel: BlurPanel?
    init(panel: BlurPanel) { self.panel = panel }
    @objc func tick(_ link: CADisplayLink) { panel?.advanceAnimations(link) }
  }

  /// Design spec: blur bar corner radius is 24 pt, capped at half the bar height.
  static let maxCornerRadius = 24.0
  /// Design spec: selection-to-blur transition starts from the selection's 4 pt corner radius.
  static let selectionCornerRadius = 4.0
  /// Adjust-mode solid charcoal tint (stays 100% opaque so large subtitles never bleed through).
  private static let adjustSolidWhite = 0.13

  private let blurContainer = NSView()
  private let clip = CALayer()
  private let shimmerClipLayer = CALayer()
  private let shimmerGradientLayer = CAGradientLayer()
  private let hintBorderLayer = CALayer()
  private var look: Look?
  private var area: Rect?
  private var gaussianLayer: CALayer?
  private var solidLayer: CALayer?
  private var isPeeking = false
  private var isAdjusting = false
  private(set) var isScanning = false
  private var shimmerAnimatedSize: CGSize?
  private var targetHintOpacity = 0.0

  private var peekSpring = SmoothSpring(value: 1)
  private var adjustSpring = SmoothSpring(value: 0)
  private var hintSpring = SmoothSpring(value: 0)
  private var cornerSpring = SpringValue(value: maxCornerRadius)
  private var animatingFromSelection = false

  private var displayLink: CADisplayLink?
  private var lastFrameTimestamp: CFTimeInterval?

  /// Current blur visibility in 0...1 (1 = fully blurred, 0 = fully open during peek).
  var peekVisibility: Double { peekSpring.clampedValue }
  /// Current adjust softening progress in 0...1.
  var adjustProgress: Double { adjustSpring.clampedValue }
  /// Current hover hint border opacity in 0...1.
  var hintOpacity: Double { hintSpring.clampedValue }
  /// Current effective Gaussian radius (exposed for checks).
  var currentGaussianRadius: Double { effectiveGaussianRadius }
  /// Current presentation x-position of the scanning shimmer band inside the blur bar (exposed for checks).
  var shimmerPresentationX: Double? {
    guard isScanning, !shimmerClipLayer.isHidden else { return nil }
    return Double((shimmerGradientLayer.presentation() ?? shimmerGradientLayer).position.x)
  }

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }

  init() {
    super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    isReleasedWhenClosed = false
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    hidesOnDeactivate = false
    ignoresMouseEvents = true
    animationBehavior = .none
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]

    let root = NSView()
    root.wantsLayer = true
    blurContainer.wantsLayer = true
    clip.backgroundColor = .black
    clip.cornerCurve = .continuous
    blurContainer.layer?.mask = clip
    root.addSubview(blurContainer)

    // Design spec: 34% white shimmer sweeping left-to-right every 1.80 s while scanning, clipped to the blur bar.
    shimmerClipLayer.masksToBounds = true
    shimmerClipLayer.cornerCurve = .continuous
    shimmerClipLayer.isHidden = true
    shimmerGradientLayer.colors = [
      NSColor.white.withAlphaComponent(0.0).cgColor,
      NSColor.white.withAlphaComponent(0.16).cgColor,
      NSColor.white.withAlphaComponent(0.34).cgColor,
      NSColor.white.withAlphaComponent(0.16).cgColor,
      NSColor.white.withAlphaComponent(0.0).cgColor,
    ]
    shimmerGradientLayer.locations = [0.0, 0.30, 0.50, 0.70, 1.0]
    shimmerGradientLayer.startPoint = CGPoint(x: 0, y: 0.5)
    shimmerGradientLayer.endPoint = CGPoint(x: 1, y: 0.5)
    shimmerClipLayer.addSublayer(shimmerGradientLayer)
    root.layer?.addSublayer(shimmerClipLayer)

    hintBorderLayer.cornerCurve = .continuous
    hintBorderLayer.borderWidth = 1.0
    hintBorderLayer.borderColor = NSColor.white.cgColor
    hintBorderLayer.shadowColor = NSColor.black.cgColor
    hintBorderLayer.shadowOpacity = 0.45
    hintBorderLayer.shadowRadius = 0.75
    hintBorderLayer.shadowOffset = .zero
    hintBorderLayer.opacity = 0
    root.layer?.addSublayer(hintBorderLayer)

    contentView = root
  }

  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

  override func orderOut(_ sender: Any?) {
    stopDisplayLink()
    stopShimmerAnimation()
    isScanning = false
    animatingFromSelection = false
    peekSpring.snap(to: isPeeking ? 0 : 1)
    adjustSpring.snap(to: isAdjusting ? 1 : 0)
    hintSpring.snap(to: 0)
    targetHintOpacity = 0
    if let area {
      cornerSpring.snap(to: targetCornerRadius(for: area))
    }
    applyAppearance()
    super.orderOut(sender)
  }

  func cover(_ exactArea: Rect, style: BlurStyle, strength: BlurStrength) {
    let area = exactArea.roundedOut
    let hasGlass = if #available(macOS 26, *) { true } else { false }
    let resolvedStyle = style.available(glass: hasGlass, gaussian: PrivateGaussian.isAvailable)
    let radius = resolvedStyle == .gaussian ? strength.radius(areaHeight: area.height).rounded() : 0
    let adjustRadius = resolvedStyle == .gaussian ? strength.adjustRadius(areaHeight: area.height).rounded() : 0
    let look = Look(style: resolvedStyle, radius: radius, adjustRadius: adjustRadius)
    guard look != self.look || area != self.area else { return }

    // The blur is larger than the visible area and clipped. Glass bends the picture near its edges, which fills a wide,
    // low bar with a plaid pattern, and a Gaussian needs the picture around the bar to look natural at the border.
    let margin =
      switch resolvedStyle {
      case .glass: 80.0
      case .gaussian: (look.radius * 2.5).rounded()
      case .solid: 0.0
      }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    setFrame(area.appKit.insetBy(dx: -margin, dy: -margin), display: false)
    if look.style != self.look?.style || self.look == nil { fill(look) }
    let bounds = NSRect(origin: .zero, size: frame.size)
    blurContainer.frame = bounds
    blurContainer.subviews.first?.frame = bounds
    let visibleBounds = bounds.insetBy(dx: margin, dy: margin)
    clip.frame = visibleBounds
    shimmerClipLayer.frame = visibleBounds
    hintBorderLayer.frame = visibleBounds
    let targetRadius = targetCornerRadius(for: area)
    if !animatingFromSelection {
      cornerSpring.snap(to: targetRadius)
    } else {
      let reducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      cornerSpring.setTarget(targetRadius, duration: 0.45, bounce: 0.20, reducedMotion: reducedMotion)
    }
    self.look = look
    self.area = area
    applyAppearance()
    if isScanning {
      updateShimmerAnimation()
    }
    CATransaction.commit()
  }

  /// Animates a newly drawn selection smoothly into the blur bar (corner radius 4 -> 24 with bounce, blur 0 -> 1 smoothly).
  func animateFromSelection() {
    guard let area else { return }
    let targetRadius = targetCornerRadius(for: area)
    let reducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    if reducedMotion {
      animatingFromSelection = false
      cornerSpring.snap(to: targetRadius)
      peekSpring.snap(to: isPeeking ? 0 : 1)
      applyAppearance()
      return
    }
    animatingFromSelection = true
    cornerSpring.snap(to: min(Self.selectionCornerRadius, area.height / 2))
    cornerSpring.setTarget(targetRadius, duration: 0.45, bounce: 0.20, reducedMotion: false)
    if !isPeeking {
      peekSpring.snap(to: 0)
      peekSpring.setTarget(1, duration: SmoothSpring.selectionBlurDuration, reducedMotion: false)
    }
    applyAppearance()
    syncDisplayLink()
  }

  /// Opens or closes the blur smoothly for peeking.
  /// Gaussian animates its blur radius; Glass and Solid Black animate opacity because glass cannot adjust radius.
  func setPeeking(_ peeking: Bool) {
    guard peeking != isPeeking else { return }
    isPeeking = peeking
    let target = peeking ? 0.0 : 1.0
    let duration = peeking ? SmoothSpring.peekDuration : SmoothSpring.closeDuration
    let reducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || !isVisible
    peekSpring.setTarget(target, duration: duration, reducedMotion: reducedMotion)
    applyAppearance()
    syncDisplayLink()
  }

  /// Softens the blur slightly while adjusting position so subtitle placement is hinted at without becoming readable.
  func setAdjusting(_ adjusting: Bool) {
    guard adjusting != isAdjusting else { return }
    isAdjusting = adjusting
    let reducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || !isVisible
    adjustSpring.setTarget(adjusting ? 1.0 : 0.0, duration: SmoothSpring.adjustDuration, reducedMotion: reducedMotion)
    applyAppearance()
    syncDisplayLink()
  }

  /// Shows or hides the left-to-right scanning shimmer while keeping subtitles covered.
  /// Respects Reduce Motion by disabling the sweep animation, and avoids restarting an active sweep when bounds have not changed.
  func setScanning(_ scanning: Bool) {
    if scanning == isScanning {
      if scanning { updateShimmerAnimation() }
      return
    }
    isScanning = scanning
    updateShimmerAnimation()
  }

  /// Animates the hover pre-cue border (`0` idle, `0.45` dwell hint, `0.30` toolbar open).
  func setHintOpacity(_ opacity: Double) {
    let clamped = max(0, min(1, opacity))
    guard clamped != targetHintOpacity else { return }
    targetHintOpacity = clamped
    let reducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || !isVisible
    hintSpring.setTarget(clamped, duration: SmoothSpring.hintDuration, reducedMotion: reducedMotion)
    applyAppearance()
    syncDisplayLink()
  }

  private func targetCornerRadius(for area: Rect) -> Double {
    min(Self.maxCornerRadius, area.height / 2)
  }

  private var effectiveGaussianRadius: Double {
    guard let look, look.style == .gaussian else { return 0 }
    let adjust = adjustSpring.clampedValue
    let baseRadius = look.radius + (look.adjustRadius - look.radius) * adjust
    return baseRadius * peekSpring.clampedValue
  }

  private func fill(_ look: Look) {
    gaussianLayer = nil
    solidLayer = nil
    let view: NSView
    if #available(macOS 26, *), look.style == .glass {
      let glass = NSGlassEffectView()
      // `.regular` keeps large subtitles readable.
      glass.style = .clear
      view = glass
    } else {
      view = NSView()
      view.wantsLayer = true
      if look.style == .gaussian, let layer = PrivateGaussian.makeLayer(radius: effectiveGaussianRadius) {
        view.layer = layer
        gaussianLayer = layer
      } else {
        view.layer?.backgroundColor = .black
        solidLayer = view.layer
      }
    }
    blurContainer.subviews = [view]
  }

  private func applyAppearance() {
    let visibility = peekSpring.clampedValue
    let adjust = adjustSpring.clampedValue
    let maxRadius = area.map { $0.height / 2 } ?? Self.maxCornerRadius
    let currentCorner = max(0, min(cornerSpring.value, maxRadius))

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    clip.cornerRadius = currentCorner
    shimmerClipLayer.cornerRadius = currentCorner
    hintBorderLayer.cornerRadius = currentCorner
    hintBorderLayer.opacity = Float(hintSpring.clampedValue)

    if let look, look.style == .gaussian, let gaussianLayer {
      blurContainer.alphaValue = 1
      PrivateGaussian.setRadius(effectiveGaussianRadius, on: gaussianLayer)
    } else if let look, look.style == .solid {
      // Any alpha < 1 over white-on-black subtitles leaks crisp readable strokes; soften via opaque charcoal instead.
      let white = Self.adjustSolidWhite * adjust
      solidLayer?.backgroundColor = NSColor(white: white, alpha: 1).cgColor
      blurContainer.alphaValue = visibility
    } else {
      // Glass `.clear` already hints at subtitle glow while keeping 48–64 pt CJK unreadable; lowering alpha leaks crisp text.
      blurContainer.alphaValue = visibility
    }
    CATransaction.commit()
  }

  private var allSpringsSettled: Bool {
    peekSpring.isSettled && adjustSpring.isSettled && hintSpring.isSettled && cornerSpring.isSettled
  }

  private func syncDisplayLink() {
    if allSpringsSettled {
      animatingFromSelection = false
      stopDisplayLink()
    } else {
      startDisplayLink()
    }
  }

  private func startDisplayLink() {
    guard displayLink == nil, let contentView else { return }
    lastFrameTimestamp = nil
    let link = contentView.displayLink(target: DisplayLinkProxy(panel: self), selector: #selector(DisplayLinkProxy.tick(_:)))
    link.add(to: .main, forMode: .common)
    displayLink = link
  }

  private func stopDisplayLink() {
    displayLink?.invalidate()
    displayLink = nil
    lastFrameTimestamp = nil
  }

  private func updateShimmerAnimation() {
    let reducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let size = shimmerClipLayer.bounds.size
    guard isScanning, !reducedMotion, size.width > 0, size.height > 0 else {
      stopShimmerAnimation()
      return
    }
    // `AppBlur.update` runs at 4–60 Hz while scanning; keep the in-flight sweep running unless the bar changed size.
    if !shimmerClipLayer.isHidden, shimmerAnimatedSize == size, shimmerGradientLayer.animation(forKey: "scanShimmer") != nil {
      return
    }
    let width = size.width
    let height = size.height
    let bandWidth = max(120.0, width * 0.42)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    shimmerClipLayer.isHidden = false
    shimmerGradientLayer.bounds = CGRect(x: 0, y: 0, width: bandWidth, height: height)
    shimmerGradientLayer.position = CGPoint(x: -bandWidth / 2, y: height / 2)
    CATransaction.commit()

    let sweep = CABasicAnimation(keyPath: "position.x")
    sweep.fromValue = -bandWidth / 2
    sweep.toValue = width + bandWidth / 2
    sweep.duration = 1.80
    sweep.repeatCount = .infinity
    sweep.timingFunction = CAMediaTimingFunction(controlPoints: 0.45, 0.0, 0.55, 1.0)
    shimmerGradientLayer.removeAnimation(forKey: "scanShimmer")
    shimmerGradientLayer.add(sweep, forKey: "scanShimmer")
    shimmerAnimatedSize = size
  }

  private func stopShimmerAnimation() {
    shimmerAnimatedSize = nil
    shimmerGradientLayer.removeAnimation(forKey: "scanShimmer")
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    shimmerClipLayer.isHidden = true
    CATransaction.commit()
  }

  private func advanceAnimations(_ link: CADisplayLink) {
    let rawDT = lastFrameTimestamp.map { link.timestamp - $0 } ?? (link.targetTimestamp - link.timestamp)
    lastFrameTimestamp = link.timestamp
    let dt = max(1.0 / 240, min(rawDT, 0.1))
    peekSpring.step(dt: dt)
    adjustSpring.step(dt: dt)
    hintSpring.step(dt: dt)
    cornerSpring.step(dt: dt)
    applyAppearance()
    if allSpringsSettled {
      animatingFromSelection = false
      stopDisplayLink()
    }
  }
}
