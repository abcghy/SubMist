import AppKit
import SubMistCore

/// Sits on top of the blur while its position is being adjusted:
/// drag inside to move (with center snapping and rubber-band bounds), drag an edge/corner handle to resize,
/// or use arrow keys (1 pt, Shift 10 pt). Escape or Return finishes adjusting.
@MainActor
final class AdjustPanel: NSPanel {
  /// Half-size of corner hit targets (28 × 28); edge hit targets are 20 pt thick (±10 pt).
  static let cornerReach = 14.0
  static let edgeReach = 10.0

  struct Callbacks {
    var onDrag: (_ from: Rect, _ edges: AreaEdges, _ dx: Double, _ dy: Double) -> DragResult
    var onDragEnd: (_ current: Rect, _ edges: AreaEdges) -> Void
    var onDragActiveChange: (Bool) -> Void
    var onNudge: (_ dx: Double, _ dy: Double) -> Void
    var onDone: () -> Void
  }

  private let adjustView = AdjustView()
  private let guidePanel = NonActivatingPanel(levelOffset: 1)
  private let chipPanel = NonActivatingPanel(levelOffset: 3)
  private let chipView = SizeChipView()

  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }

  var ownWindowIDs: Set<Int> {
    var ids: Set<Int> = [windowNumber, guidePanel.windowNumber, chipPanel.windowNumber]
    ids.remove(-1)
    return ids
  }

  init(callbacks: Callbacks) {
    super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    isReleasedWhenClosed = false
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    hidesOnDeactivate = false
    animationBehavior = .none
    level = NSWindow.Level(NSWindow.Level.floating.rawValue + 1)
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]

    guidePanel.ignoresMouseEvents = true
    guidePanel.contentView = CenterGuideView()

    chipPanel.ignoresMouseEvents = true
    chipPanel.contentView = chipView

    adjustView.onDrag = { [weak self] from, edges, dx, dy, pointer in
      guard let self else { return }
      let result = callbacks.onDrag(from, edges, dx, dy)
      self.updateGuide(snapped: result.snappedCenterX)
      self.updateChip(area: result.rect, pointer: pointer)
    }
    adjustView.onDragEnd = { [weak self] current, edges in
      guard let self else { return }
      self.hideDragOverlays()
      callbacks.onDragEnd(current, edges)
    }
    adjustView.onDragActiveChange = { [weak self] active in
      if !active { self?.hideDragOverlays() }
      callbacks.onDragActiveChange(active)
    }
    adjustView.onNudge = callbacks.onNudge
    adjustView.onDone = callbacks.onDone

    contentView = adjustView
    makeFirstResponder(adjustView)
  }

  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

  private var playerFrame: Rect = .zero

  func cover(_ area: Rect, playerFrame: Rect, becomeKey: Bool = false) {
    self.playerFrame = playerFrame
    let wasVisible = isVisible
    let targetFrame = area.appKit.insetBy(dx: -Self.cornerReach, dy: -Self.cornerReach)
    if targetFrame != frame {
      setFrame(targetFrame, display: true)
      adjustView.needsDisplay = true
    }
    if !wasVisible {
      let reducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      alphaValue = reducedMotion ? 1 : 0
      orderFrontRegardless()
      if !reducedMotion {
        NSAnimationContext.runAnimationGroup { ctx in
          ctx.duration = SmoothSpring.adjustDuration
          ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
          animator().alphaValue = 1
        }
      }
    }
    if becomeKey && !isKeyWindow {
      makeKey()
      makeFirstResponder(adjustView)
    }
  }

  override func orderOut(_ sender: Any?) {
    hideDragOverlays()
    adjustView.cancelDrag()
    super.orderOut(sender)
  }

  private func updateGuide(snapped: Bool) {
    guard snapped, playerFrame.width > 0, playerFrame.height > 0 else {
      if guidePanel.isVisible { guidePanel.orderOut(nil) }
      return
    }
    let guideRect = Rect(x: playerFrame.midX - 1.5, y: playerFrame.y, width: 3, height: playerFrame.height)
    guidePanel.setFrame(guideRect.appKit, display: true)
    if !guidePanel.isVisible { guidePanel.orderFrontRegardless() }
  }

  private func updateChip(area: Rect, pointer: Point) {
    let text = "\(Int(area.width.rounded())) × \(Int(area.height.rounded()))"
    let size = chipView.configure(text: text)
    let screen = screenRect(containing: pointer)
    let origin = ToolbarLayout.sizeChipOrigin(pointer: pointer, chipSize: size, screen: screen, offsetX: 14, offsetY: 16)
    chipPanel.setFrame(Rect(x: origin.x, y: origin.y, width: size.width, height: size.height).appKit, display: true)
    if !chipPanel.isVisible { chipPanel.orderFrontRegardless() }
  }

  private func hideDragOverlays() {
    if guidePanel.isVisible { guidePanel.orderOut(nil) }
    if chipPanel.isVisible { chipPanel.orderOut(nil) }
  }

  private func screenRect(containing point: Point) -> Rect {
    let screens = NSScreen.screens.map { Rect(appKit: $0.frame) }
    return screens.first { $0.contains(point) } ?? screens.first ?? Rect(x: 0, y: 0, width: 1920, height: 1080)
  }
}

private final class AdjustView: NSView {
  var onDrag: ((Rect, AreaEdges, Double, Double, Point) -> Void)?
  var onDragEnd: ((Rect, AreaEdges) -> Void)?
  var onDragActiveChange: ((Bool) -> Void)?
  var onNudge: ((Double, Double) -> Void)?
  var onDone: (() -> Void)?

  private struct DragSession {
    var startMouse: NSPoint
    var startArea: Rect
    var edges: AreaEdges
    var moved: Bool
  }

  private var drag: DragSession?

  override var acceptsFirstResponder: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  func cancelDrag() {
    if let drag, drag.moved {
      onDragActiveChange?(false)
    }
    drag = nil
  }

  override func isAccessibilityElement() -> Bool { true }
  override func accessibilityRole() -> NSAccessibility.Role? { .group }
  override func accessibilityLabel() -> String? {
    String(localized: "Move or resize blur area, use arrow keys to nudge")
  }

  override func draw(_ dirtyRect: NSRect) {
    let inset = AdjustPanel.cornerReach
    let box = bounds.insetBy(dx: inset, dy: inset)
    guard box.width > 0, box.height > 0 else { return }
    let radius = min(BlurPanel.maxCornerRadius, box.height / 2)

    // Fully transparent pixels let clicks fall through to the video. Fill the interior AND the outer
    // clickable reach (edges ±10 pt, corners ±14 pt) so handle hits outside the border always land on this panel.
    NSColor.black.withAlphaComponent(0.02).setFill()
    NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius).fill()
    box.insetBy(dx: 0, dy: -AdjustPanel.edgeReach).fill()
    box.insetBy(dx: -AdjustPanel.edgeReach, dy: 0).fill()
    let cornerSize = AdjustPanel.cornerReach * 2
    for pt in [
      NSPoint(x: box.minX, y: box.minY), NSPoint(x: box.maxX, y: box.minY),
      NSPoint(x: box.minX, y: box.maxY), NSPoint(x: box.maxX, y: box.maxY),
    ] {
      NSRect(x: pt.x - AdjustPanel.cornerReach, y: pt.y - AdjustPanel.cornerReach, width: cornerSize, height: cornerSize).fill()
    }

    // Outer 0.5 pt dark hairline + 1.5 pt white border + subtle inner 0.5 pt dark hairline for contrast on any scene.
    let outerDark = NSBezierPath(roundedRect: box.insetBy(dx: -1.0, dy: -1.0), xRadius: radius + 1.0, yRadius: radius + 1.0)
    outerDark.lineWidth = 0.5
    NSColor.black.withAlphaComponent(0.55).setStroke()
    outerDark.stroke()

    let whiteLine = NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius)
    whiteLine.lineWidth = 1.5
    NSColor.white.setStroke()
    whiteLine.stroke()

    let innerDark = NSBezierPath(roundedRect: box.insetBy(dx: 1.0, dy: 1.0), xRadius: max(0, radius - 1.0), yRadius: max(0, radius - 1.0))
    innerDark.lineWidth = 0.5
    NSColor.black.withAlphaComponent(0.30).setStroke()
    innerDark.stroke()

    drawCenterMoveGlyph(in: box)
    drawHandles(around: box)
  }

  private func drawCenterMoveGlyph(in box: NSRect) {
    guard box.width >= 60, box.height >= 28 else { return }
    let config = NSImage.SymbolConfiguration(pointSize: 18, weight: .medium)
    guard
      let symbol = NSImage(
        systemSymbolName: "arrow.up.and.down.and.arrow.left.and.right", accessibilityDescription: nil
      )?.withSymbolConfiguration(config)
    else { return }
    let size = symbol.size
    let rect = NSRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.75)
    shadow.shadowBlurRadius = 2.0
    shadow.shadowOffset = .zero
    shadow.set()
    NSColor.white.set()
    symbol.draw(in: rect)
    NSGraphicsContext.restoreGraphicsState()
  }

  private func drawHandles(around box: NSRect) {
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.38)
    shadow.shadowBlurRadius = 3.0
    shadow.shadowOffset = NSSize(width: 0, height: -1)

    func drawPill(_ rect: NSRect, radius: Double) {
      NSGraphicsContext.saveGraphicsState()
      shadow.set()
      let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
      NSColor.white.setFill()
      path.fill()
      NSGraphicsContext.restoreGraphicsState()

      let stroke = NSBezierPath(roundedRect: rect.insetBy(dx: -0.25, dy: -0.25), xRadius: radius + 0.25, yRadius: radius + 0.25)
      stroke.lineWidth = 0.5
      NSColor.black.withAlphaComponent(0.42).setStroke()
      stroke.stroke()
    }

    // Four edge pills: 28 × 6 (horizontal) and 6 × 28 (vertical), fully rounded.
    let hLen = min(28.0, max(12.0, box.width - 36))
    let vLen = min(28.0, max(12.0, box.height - 20))
    drawPill(NSRect(x: box.midX - hLen / 2, y: box.maxY - 3, width: hLen, height: 6), radius: 3)
    drawPill(NSRect(x: box.midX - hLen / 2, y: box.minY - 3, width: hLen, height: 6), radius: 3)
    drawPill(NSRect(x: box.minX - 3, y: box.midY - vLen / 2, width: 6, height: vLen), radius: 3)
    drawPill(NSRect(x: box.maxX - 3, y: box.midY - vLen / 2, width: 6, height: vLen), radius: 3)

    // Four corner circles: 10 × 10.
    let corners = [
      NSPoint(x: box.minX, y: box.minY),
      NSPoint(x: box.maxX, y: box.minY),
      NSPoint(x: box.minX, y: box.maxY),
      NSPoint(x: box.maxX, y: box.maxY),
    ]
    for c in corners {
      drawPill(NSRect(x: c.x - 5, y: c.y - 5, width: 10, height: 10), radius: 5)
    }
  }

  override func resetCursorRects() {
    let cornerSize = AdjustPanel.cornerReach * 2
    let edgeThick = AdjustPanel.edgeReach * 2
    let inset = AdjustPanel.cornerReach
    let box = bounds.insetBy(dx: inset, dy: inset)
    guard box.width > 0, box.height > 0 else { return }

    addCursorRect(box, cursor: .openHand)

    // Four sides: 20 pt thick.
    let hSideWidth = max(0, box.width - cornerSize)
    let vSideHeight = max(0, box.height - cornerSize)
    addCursorRect(
      NSRect(x: box.minX + AdjustPanel.cornerReach, y: box.minY - AdjustPanel.edgeReach, width: hSideWidth, height: edgeThick),
      cursor: .resizeUpDown)
    addCursorRect(
      NSRect(x: box.minX + AdjustPanel.cornerReach, y: box.maxY - AdjustPanel.edgeReach, width: hSideWidth, height: edgeThick),
      cursor: .resizeUpDown)
    addCursorRect(
      NSRect(x: box.minX - AdjustPanel.edgeReach, y: box.minY + AdjustPanel.cornerReach, width: edgeThick, height: vSideHeight),
      cursor: .resizeLeftRight)
    addCursorRect(
      NSRect(x: box.maxX - AdjustPanel.edgeReach, y: box.minY + AdjustPanel.cornerReach, width: edgeThick, height: vSideHeight),
      cursor: .resizeLeftRight)

    // Four corners: 28 × 28.
    let cornerPositions: [(NSPoint, Bool)] = [
      (NSPoint(x: box.minX, y: box.minY), true),  // bottom-left (NESW)
      (NSPoint(x: box.maxX, y: box.maxY), true),  // top-right (NESW)
      (NSPoint(x: box.minX, y: box.maxY), false),  // top-left (NWSE)
      (NSPoint(x: box.maxX, y: box.minY), false),  // bottom-right (NWSE)
    ]
    for (pt, isNESW) in cornerPositions {
      let cursor: NSCursor
      if #available(macOS 15, *) {
        cursor = NSCursor.frameResize(position: isNESW ? .topRight : .topLeft, directions: .all)
      } else {
        cursor = .crosshair
      }
      addCursorRect(
        NSRect(x: pt.x - AdjustPanel.cornerReach, y: pt.y - AdjustPanel.cornerReach, width: cornerSize, height: cornerSize),
        cursor: cursor
      )
    }
  }

  override func mouseDown(with event: NSEvent) {
    guard let window else { return }
    let mouse = window.convertPoint(toScreen: event.locationInWindow)
    let area = Rect(appKit: window.frame.insetBy(dx: AdjustPanel.cornerReach, dy: AdjustPanel.cornerReach))
    let corePoint = Rect(appKit: NSRect(origin: mouse, size: .zero))
    let edges = area.handleEdges(
      at: Point(x: corePoint.x, y: corePoint.y), edgeReach: AdjustPanel.edgeReach, cornerReach: AdjustPanel.cornerReach)
    drag = DragSession(startMouse: mouse, startArea: area, edges: edges, moved: false)
  }

  override func mouseDragged(with event: NSEvent) {
    guard var session = drag, let window else { return }
    let mouse = window.convertPoint(toScreen: event.locationInWindow)
    let dx = mouse.x - session.startMouse.x
    let dy = session.startMouse.y - mouse.y
    if !session.moved {
      session.moved = true
      drag = session
      onDragActiveChange?(true)
    }
    let coreOrigin = Rect(appKit: NSRect(origin: mouse, size: .zero))
    onDrag?(session.startArea, session.edges, dx, dy, Point(x: coreOrigin.x, y: coreOrigin.y))
  }

  override func mouseUp(with event: NSEvent) {
    guard let session = drag, let window else { return }
    drag = nil
    let currentArea = Rect(appKit: window.frame.insetBy(dx: AdjustPanel.cornerReach, dy: AdjustPanel.cornerReach))
    if session.moved {
      onDragEnd?(currentArea, session.edges)
      onDragActiveChange?(false)
    }
  }

  override func keyDown(with event: NSEvent) {
    let step = event.modifierFlags.contains(.shift) ? 10.0 : 1.0
    switch event.keyCode {
    case 123: onNudge?(-step, 0)  // Left arrow
    case 124: onNudge?(step, 0)  // Right arrow
    case 125: onNudge?(0, step)  // Down arrow (Core y increases downward)
    case 126: onNudge?(0, -step)  // Up arrow
    case 53, 36, 76: onDone?()  // Escape, Return, Enter
    default: super.keyDown(with: event)
    }
  }

  override func cancelOperation(_ sender: Any?) {
    onDone?()
  }
}

/// Crisp 1 pt vertical white center-snap guide line with 0.5 pt dark shadow.
private final class CenterGuideView: NSView {
  override func draw(_ dirtyRect: NSRect) {
    let line = NSRect(x: bounds.midX - 0.5, y: 0, width: 1, height: bounds.height)
    NSColor.black.withAlphaComponent(0.45).setFill()
    line.insetBy(dx: -0.5, dy: 0).fill()
    NSColor.white.withAlphaComponent(0.92).setFill()
    line.fill()
  }
}

/// Shared size readout pill (`height 24`, `cornerRadius 12`, `font 12 pt` tabular digits, horizontal padding `9`).
final class SizeChipView: NSView {
  private var text = ""

  func configure(text: String) -> Size {
    self.text = text
    needsDisplay = true
    let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    let measured = (text as NSString).size(withAttributes: [.font: font])
    return Size(width: (measured.width + 18).rounded(.up), height: 24)
  }

  override func draw(_ dirtyRect: NSRect) {
    let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    let pill = NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12)
    NSColor(white: 0.08, alpha: reduceTransparency ? 1.0 : 0.78).setFill()
    pill.fill()

    let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
    let size = (text as NSString).size(withAttributes: attrs)
    let origin = NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2)
    (text as NSString).draw(at: origin, withAttributes: attrs)
  }
}
