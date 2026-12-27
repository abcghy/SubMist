import AppKit
import SubMistCore

/// The blur itself. Mouse events always go through it to the video.
@MainActor
final class BlurPanel: NSPanel {
  private struct Look: Equatable {
    var style: BlurStyle
    var radius: Double
  }

  /// Avoids a retain cycle because `CADisplayLink` strongly holds its target until invalidated.
  @MainActor
  private final class DisplayLinkProxy: NSObject {
    weak var panel: BlurPanel?
    init(panel: BlurPanel) { self.panel = panel }
    @objc func tick(_ link: CADisplayLink) { panel?.advancePeek(link) }
  }

  private static let cornerRadius = 12.0
  private let clip = CALayer()
  private var look: Look?
  private var area: Rect?
  private var gaussianLayer: CALayer?
  private var isPeeking = false
  private var peekSpring = SmoothSpring(value: 1)
  private var displayLink: CADisplayLink?
  private var lastFrameTimestamp: CFTimeInterval?

  /// Current blur visibility in 0...1 (1 = fully blurred, 0 = fully open during peek).
  var peekVisibility: Double { peekSpring.clampedValue }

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
    clip.backgroundColor = .black
    clip.cornerCurve = .continuous
    let content = NSView()
    content.wantsLayer = true
    content.layer?.mask = clip
    contentView = content
  }

  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

  override func orderOut(_ sender: Any?) {
    stopDisplayLink()
    peekSpring.snap(to: isPeeking ? 0 : 1)
    applyPeekAppearance()
    super.orderOut(sender)
  }

  func cover(_ exactArea: Rect, style: BlurStyle, strength: BlurStrength) {
    let area = exactArea.roundedOut
    let hasGlass = if #available(macOS 26, *) { true } else { false }
    let style = style.available(glass: hasGlass, gaussian: PrivateGaussian.isAvailable)
    let look = Look(style: style, radius: style == .gaussian ? strength.radius(areaHeight: area.height).rounded() : 0)
    guard look != self.look || area != self.area else { return }

    // The blur is larger than the visible area and clipped. Glass bends the picture near its edges, which fills a wide,
    // low bar with a plaid pattern, and a Gaussian needs the picture around the bar to look natural at the border.
    let margin =
      switch style {
      case .glass: 80.0
      case .gaussian: (look.radius * 2.5).rounded()
      case .solid: 0.0
      }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    setFrame(area.appKit.insetBy(dx: -margin, dy: -margin), display: false)
    if look.style != self.look?.style || self.look == nil { fill(look) }
    let bounds = NSRect(origin: .zero, size: frame.size)
    contentView?.subviews.first?.frame = bounds
    clip.frame = bounds.insetBy(dx: margin, dy: margin)
    clip.cornerRadius = min(Self.cornerRadius, area.height / 2)
    self.look = look
    self.area = area
    applyPeekAppearance()
    CATransaction.commit()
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
    applyPeekAppearance()
    if peekSpring.isSettled {
      stopDisplayLink()
    } else {
      startDisplayLink()
    }
  }

  private func fill(_ look: Look) {
    gaussianLayer = nil
    let view: NSView
    if #available(macOS 26, *), look.style == .glass {
      let glass = NSGlassEffectView()
      // `.regular` keeps large subtitles readable.
      glass.style = .clear
      view = glass
    } else {
      view = NSView()
      view.wantsLayer = true
      if look.style == .gaussian, let layer = PrivateGaussian.makeLayer(radius: look.radius * peekSpring.clampedValue) {
        view.layer = layer
        gaussianLayer = layer
      } else {
        view.layer?.backgroundColor = .black
      }
    }
    contentView?.subviews = [view]
  }

  private func applyPeekAppearance() {
    let visibility = peekSpring.clampedValue
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if let look, look.style == .gaussian, let gaussianLayer {
      alphaValue = 1
      PrivateGaussian.setRadius(look.radius * visibility, on: gaussianLayer)
    } else {
      alphaValue = visibility
    }
    CATransaction.commit()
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

  private func advancePeek(_ link: CADisplayLink) {
    let rawDT = lastFrameTimestamp.map { link.timestamp - $0 } ?? (link.targetTimestamp - link.timestamp)
    lastFrameTimestamp = link.timestamp
    let dt = max(1.0 / 240, min(rawDT, 0.1))
    peekSpring.step(dt: dt)
    applyPeekAppearance()
    if peekSpring.isSettled { stopDisplayLink() }
  }
}
