import AppKit
import Observation
import SubMistCore
import SwiftUI

/// Lets the user draw an area anywhere on screen, like taking a screenshot. Escape or Cancel exits.
/// Shows a top prompt pill, a live size readout pill near the cursor, and a too-small reminder if released under 80 × 24.
@MainActor
final class AreaPicker {
  private(set) var panels: [NSPanel] = []
  private var finish: ((Rect?) -> Void)?
  private let promptState = PickerPromptState()

  func begin(_ finish: @escaping (Rect?) -> Void) {
    end(nil)
    self.finish = finish
    promptState.isTooSmall = false
    promptState.refreshAccessibility()

    let mouseScreen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.screens.first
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

      let view = PickerView(screenFrame: Rect(appKit: screen.frame))
      view.finish = { [weak self] area in self?.end(area) }
      view.onTooSmall = { [weak self] in self?.promptState.isTooSmall = true }
      view.onDragStart = { [weak self] in self?.promptState.isTooSmall = false }

      if screen == mouseScreen {
        let promptHost = FirstMouseHostingView(
          rootView: PickerPromptBar(state: promptState, onCancel: { [weak self] in self?.end(nil) })
        )
        promptHost.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(promptHost)
        NSLayoutConstraint.activate([
          promptHost.centerXAnchor.constraint(equalTo: view.centerXAnchor),
          promptHost.topAnchor.constraint(equalTo: view.topAnchor, constant: 48),
        ])
        view.promptHost = promptHost
      }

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

@MainActor
@Observable
private final class PickerPromptState {
  var isTooSmall = false
  var reduceTransparency = false

  func refreshAccessibility() {
    reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
  }
}

private struct PickerPromptBar: View {
  @Bindable var state: PickerPromptState
  let onCancel: () -> Void

  var body: some View {
    HStack(spacing: 8) {
      promptCapsule {
        Text(
          state.isTooSmall
            ? String(localized: "Area is too small, drag a bit larger")
            : String(localized: "Drag over the subtitles")
        )
        .font(.system(size: 13, weight: .regular))
        .padding(.horizontal, 12)
      }
      promptCapsule {
        Button(action: onCancel) {
          Text("Cancel")
            .font(.system(size: 13, weight: .regular))
            .padding(.horizontal, 14)
            .frame(height: 36)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Cancel"))
      }
    }
    .fixedSize()
  }

  @ViewBuilder
  private func promptCapsule<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    let shape = Capsule()
    if state.reduceTransparency {
      content()
        .foregroundStyle(.white)
        .padding(4)
        .frame(height: 44)
        .background(shape.fill(Color(white: 0.14)))
        .overlay(shape.stroke(Color.white.opacity(0.24), lineWidth: 0.75))
        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
    } else if #available(macOS 26, *) {
      content()
        .foregroundStyle(.primary)
        .padding(4)
        .frame(height: 44)
        .glassEffect(.regular, in: shape)
    } else {
      content()
        .foregroundStyle(.white)
        .padding(4)
        .frame(height: 44)
        .background(shape.fill(Color(white: 0.15, opacity: 0.86)))
        .overlay(shape.stroke(Color.white.opacity(0.24), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
    }
  }
}

private final class PickerView: NSView {
  var finish: ((Rect?) -> Void)?
  var onTooSmall: (() -> Void)?
  var onDragStart: (() -> Void)?
  weak var promptHost: NSView?

  private let screenFrame: Rect
  private let sizeChip = SizeChipView()
  private var start: NSPoint?
  private var selection: NSRect?

  init(screenFrame: Rect) {
    self.screenFrame = screenFrame
    super.init(frame: .zero)
    sizeChip.isHidden = true
    addSubview(sizeChip)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var acceptsFirstResponder: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

  override func draw(_ dirtyRect: NSRect) {
    // Design spec: dim outside selection by 32% black.
    NSColor.black.withAlphaComponent(0.32).setFill()
    bounds.fill()
    guard let selection else { return }

    // Clear cutout with 4 pt corner radius so the video inside is crisp.
    let cutout = NSBezierPath(roundedRect: selection, xRadius: 4, yRadius: 4)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current?.compositingOperation = .copy
    NSColor.clear.setFill()
    cutout.fill()
    NSGraphicsContext.restoreGraphicsState()

    // Outer 0.5 pt dark hairline + 1 pt white selection border.
    let darkOutline = NSBezierPath(roundedRect: selection.insetBy(dx: -1.0, dy: -1.0), xRadius: 5, yRadius: 5)
    darkOutline.lineWidth = 0.5
    NSColor.black.withAlphaComponent(0.50).setStroke()
    darkOutline.stroke()

    let whiteOutline = NSBezierPath(roundedRect: selection.insetBy(dx: -0.5, dy: -0.5), xRadius: 4.5, yRadius: 4.5)
    whiteOutline.lineWidth = 1.0
    NSColor.white.setStroke()
    whiteOutline.stroke()
  }

  override func mouseDown(with event: NSEvent) {
    if let promptHost, promptHost.frame.contains(event.locationInWindow) { return }
    start = event.locationInWindow
    onDragStart?()
  }

  override func mouseDragged(with event: NSEvent) {
    guard let start, let window else { return }
    let end = event.locationInWindow
    let rect = NSRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
    selection = rect
    if rect.width > 4 || rect.height > 4 {
      let screenPoint = window.convertPoint(toScreen: end)
      let corePoint = Rect(appKit: NSRect(origin: screenPoint, size: .zero))
      let chipSize = sizeChip.configure(text: "\(Int(rect.width.rounded())) × \(Int(rect.height.rounded()))")
      let origin = ToolbarLayout.sizeChipOrigin(
        pointer: Point(x: corePoint.x, y: corePoint.y), chipSize: chipSize, screen: screenFrame, offsetX: 14, offsetY: 16)
      let localFrame = window.convertFromScreen(Rect(x: origin.x, y: origin.y, width: chipSize.width, height: chipSize.height).appKit)
      sizeChip.frame = localFrame
      sizeChip.isHidden = false
    } else {
      sizeChip.isHidden = true
    }
    needsDisplay = true
  }

  override func mouseUp(with event: NSEvent) {
    guard let start, let window else { return }
    self.start = nil
    sizeChip.isHidden = true
    let a = window.convertPoint(toScreen: start)
    let b = window.convertPoint(toScreen: event.locationInWindow)
    let drawn = Rect(appKit: NSRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)))
    if let area = Rect(draggedFrom: drawn.x, drawn.y, to: drawn.x + drawn.width, drawn.y + drawn.height) {
      finish?(area)
    } else {
      // A click or too-small drag: keep picker open and remind the user to drag a larger area.
      selection = nil
      needsDisplay = true
      onTooSmall?()
    }
  }

  override func cancelOperation(_ sender: Any?) { finish?(nil) }
  override func keyDown(with event: NSEvent) {
    if event.keyCode == 53 {
      finish?(nil)
      return
    }
    interpretKeyEvents([event])
  }
}
