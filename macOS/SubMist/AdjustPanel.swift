import AppKit
import SubMistCore

/// Sits on top of the blur while its position is being adjusted: drag inside to move, drag an edge or corner to resize.
@MainActor
final class AdjustPanel: NSPanel {
  static let reach = 8.0

  init(change: @escaping (_ from: Rect, _ edges: AreaEdges, _ dx: Double, _ dy: Double) -> Void) {
    super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    isReleasedWhenClosed = false
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    hidesOnDeactivate = false
    animationBehavior = .none
    level = NSWindow.Level(NSWindow.Level.floating.rawValue + 1)
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    let view = AdjustView()
    view.change = change
    contentView = view
  }

  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

  func cover(_ area: Rect) {
    let frame = area.appKit.insetBy(dx: -Self.reach, dy: -Self.reach)
    if frame != self.frame { setFrame(frame, display: true) }
    if !isVisible { orderFrontRegardless() }
  }
}

private final class AdjustView: NSView {
  var change: ((Rect, AreaEdges, Double, Double) -> Void)?
  private var drag: (mouse: NSPoint, area: Rect, edges: AreaEdges)?

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func draw(_ dirtyRect: NSRect) {
    // Fully transparent pixels would let clicks through to the video.
    NSColor.black.withAlphaComponent(0.02).setFill()
    bounds.fill()
    let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: AdjustPanel.reach, dy: AdjustPanel.reach), xRadius: 12, yRadius: 12)
    outline.lineWidth = 2
    NSColor.controlAccentColor.setStroke()
    outline.stroke()
  }

  override func resetCursorRects() {
    let r = AdjustPanel.reach * 2
    let inner = bounds.insetBy(dx: r, dy: r)
    addCursorRect(inner, cursor: .openHand)
    for x in [bounds.minX, bounds.maxX - r] {
      addCursorRect(NSRect(x: x, y: inner.minY, width: r, height: inner.height), cursor: .resizeLeftRight)
    }
    for y in [bounds.minY, bounds.maxY - r] {
      addCursorRect(NSRect(x: inner.minX, y: y, width: inner.width, height: r), cursor: .resizeUpDown)
    }
    for x in [bounds.minX, bounds.maxX - r] {
      for y in [bounds.minY, bounds.maxY - r] { addCursorRect(NSRect(x: x, y: y, width: r, height: r), cursor: .crosshair) }
    }
  }

  override func mouseDown(with event: NSEvent) {
    guard let window else { return }
    let mouse = window.convertPoint(toScreen: event.locationInWindow)
    let area = Rect(appKit: window.frame.insetBy(dx: AdjustPanel.reach, dy: AdjustPanel.reach))
    let point = Rect(appKit: NSRect(origin: mouse, size: .zero))
    drag = (mouse, area, area.edges(nearX: point.x, y: point.y, reach: AdjustPanel.reach))
  }

  override func mouseDragged(with event: NSEvent) {
    guard let drag, let window else { return }
    let mouse = window.convertPoint(toScreen: event.locationInWindow)
    change?(drag.area, drag.edges, mouse.x - drag.mouse.x, drag.mouse.y - mouse.y)
  }

  override func mouseUp(with event: NSEvent) { drag = nil }
}
