import AppKit
import Observation
import SubMistCore

/// The blur over one app's player window.
@MainActor
@Observable
final class AppBlur: Identifiable {
  let appName: String
  let owner: Int
  var isShown = true
  var isAdjusting = false

  @ObservationIgnored let panel = BlurPanel()
  @ObservationIgnored private(set) var adjustPanel: AdjustPanel?
  @ObservationIgnored private(set) var area: RelativeArea
  @ObservationIgnored private var tracker: PlayerTracker
  @ObservationIgnored private var playerFrame: Rect
  @ObservationIgnored private var lastRemembered = Date.distantPast

  nonisolated var id: Int { owner }

  init(area: Rect, player: WindowSnapshot) {
    owner = player.owner
    let app = NSRunningApplication(processIdentifier: pid_t(player.owner))
    appName = app?.localizedName ?? "?"
    self.area = RelativeArea(area, in: player.frame)
    playerFrame = player.frame
    let windows = WindowList.initialWindows(safariOwner: app?.bundleIdentifier == "com.apple.Safari" ? player.owner : nil)
    tracker = PlayerTracker(
      player: player, existing: windows.ids, screens: NSScreen.screens.map { Rect(appKit: $0.frame) },
      safariOffScreen: windows.safariOffScreen)
  }

  var isRunning: Bool { NSRunningApplication(processIdentifier: pid_t(owner)).map { !$0.isTerminated } ?? false }

  /// Puts the blur where it belongs. Returns true when the player has moved since the last call.
  @discardableResult
  func update(windows: [WindowSnapshot], enabled: Bool, peeking: Bool = false, style: BlurStyle, strength: BlurStrength) -> Bool {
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
    playerFrame = player.frame
    let visible = area.resolved(in: player.frame)
    panel.cover(visible, style: style, strength: strength)
    stack(over: player, area: visible, windows: windows)
    panel.setPeeking(peeking)
    if isAdjusting { showAdjustPanel(visible) } else { adjustPanel?.orderOut(nil) }
    return moved
  }

  func hide() {
    if panel.isVisible { panel.orderOut(nil) }
    adjustPanel?.orderOut(nil)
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

  private func showAdjustPanel(_ visible: Rect) {
    let adjust =
      adjustPanel
      ?? AdjustPanel { [weak self] from, edges, dx, dy in
        guard let self else { return }
        let changed = from.dragged(edges, dx: dx, dy: dy, within: playerFrame)
        area = RelativeArea(changed, in: playerFrame)
        adjustPanel?.cover(changed)
        onAreaChange?()
      }
    adjustPanel = adjust
    adjust.cover(visible)
  }

  @ObservationIgnored var onAreaChange: (() -> Void)?
}
