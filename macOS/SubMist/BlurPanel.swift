import AppKit
import SubMistCore

/// The blur itself. Mouse events always go through it to the video.
@MainActor
final class BlurPanel: NSPanel {
  private struct Look: Equatable {
    var style: BlurStyle
    var radius: Double
  }

  private static let cornerRadius = 12.0
  private let clip = CALayer()
  private var look: Look?
  private var area: Rect?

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
    if look != self.look { fill(look) }
    let bounds = NSRect(origin: .zero, size: frame.size)
    contentView?.subviews.first?.frame = bounds
    clip.frame = bounds.insetBy(dx: margin, dy: margin)
    clip.cornerRadius = min(Self.cornerRadius, area.height / 2)
    CATransaction.commit()
    self.look = look
    self.area = area
  }

  private func fill(_ look: Look) {
    let view: NSView
    if #available(macOS 26, *), look.style == .glass {
      let glass = NSGlassEffectView()
      // `.regular` keeps large subtitles readable.
      glass.style = .clear
      view = glass
    } else {
      view = NSView()
      view.wantsLayer = true
      if look.style == .gaussian, let layer = PrivateGaussian.makeLayer(radius: look.radius) {
        view.layer = layer
      } else {
        view.layer?.backgroundColor = .black
      }
    }
    contentView?.subviews = [view]
  }
}
