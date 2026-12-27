import AppKit
import SubMistCore

/// Lets the user draw an area anywhere on screen, like taking a screenshot. Escape cancels.
@MainActor
final class AreaPicker {
  private(set) var panels: [NSPanel] = []
  private var finish: ((Rect?) -> Void)?

  func begin(_ finish: @escaping (Rect?) -> Void) {
    end(nil)
    self.finish = finish
    panels = NSScreen.screens.map { screen in
      let panel = KeyPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
      panel.isReleasedWhenClosed = false
      panel.isOpaque = false
      panel.backgroundColor = .clear
      panel.hasShadow = false
      panel.hidesOnDeactivate = false
      panel.animationBehavior = .none
      panel.level = .screenSaver
      panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
      let view = PickerView()
      view.finish = { [weak self] in self?.end($0) }
      panel.contentView = view
      panel.makeFirstResponder(view)
      panel.orderFrontRegardless()
      return panel
    }
    let underMouse = panels.first { $0.frame.contains(NSEvent.mouseLocation) } ?? panels.first
    underMouse?.makeKey()
  }

  private func end(_ area: Rect?) {
    for panel in panels { panel.orderOut(nil) }
    panels = []
    let finish = self.finish
    self.finish = nil
    finish?(area)
  }
}

private final class KeyPanel: NSPanel {
  override var canBecomeKey: Bool { true }
}

private final class PickerView: NSView {
  var finish: ((Rect?) -> Void)?
  private var start: NSPoint?
  private var selection: NSRect?

  override var acceptsFirstResponder: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

  override func draw(_ dirtyRect: NSRect) {
    NSColor.black.withAlphaComponent(0.25).setFill()
    bounds.fill()
    guard let selection else { return }
    NSColor.clear.setFill()
    selection.fill(using: .copy)
    NSColor.white.setStroke()
    let outline = NSBezierPath(rect: selection.insetBy(dx: -0.5, dy: -0.5))
    outline.lineWidth = 1
    outline.stroke()
  }

  override func mouseDown(with event: NSEvent) { start = event.locationInWindow }

  override func mouseDragged(with event: NSEvent) {
    guard let start else { return }
    let end = event.locationInWindow
    selection = NSRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
    needsDisplay = true
  }

  override func mouseUp(with event: NSEvent) {
    guard let start, let window else { return }
    self.start = nil
    let a = window.convertPoint(toScreen: start)
    let b = window.convertPoint(toScreen: event.locationInWindow)
    let drawn = Rect(appKit: NSRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)))
    if let area = Rect(draggedFrom: drawn.x, drawn.y, to: drawn.x + drawn.width, drawn.y + drawn.height) {
      finish?(area)
    } else {
      // A click or a tiny drag: let the user try again.
      selection = nil
      needsDisplay = true
    }
  }

  override func cancelOperation(_ sender: Any?) { finish?(nil) }
  override func keyDown(with event: NSEvent) { interpretKeyEvents([event]) }
}
