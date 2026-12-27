import AppKit
import Observation
import SubMistCore
import SwiftUI

/// Screen recording permission, which only subtitle detection needs. Launching, drawing and blurring must never get
/// here unless the user opted into automatic subtitle detection.
@MainActor
@Observable
final class ScreenCapturePermission: NSObject, NSWindowDelegate {
  /// The calls into macOS. The checks replace them, so they never make the system prompt.
  struct System {
    /// Never prompts.
    var canCapture: @MainActor () -> Bool = { CGPreflightScreenCaptureAccess() }
    /// Prompts, unless the user has already answered.
    var requestAccess: @MainActor () -> Bool = { CGRequestScreenCaptureAccess() }
    var openSettings: @MainActor () -> Void = {
      NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }
  }

  private static let requestedKey = "hasRequestedScreenCapture"

  private(set) var flow = ScreenCapturePermissionFlow()
  @ObservationIgnored private(set) var window: NSWindow?
  @ObservationIgnored let preferences: AppPreferences
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let system: System
  @ObservationIgnored private var hasRequestedThisRun = false
  @ObservationIgnored private var onGranted: (() -> Void)?
  @ObservationIgnored private var onDrawManually: (() -> Void)?

  init(preferences: AppPreferences, defaults: UserDefaults = .standard, system: System = System()) {
    self.preferences = preferences
    self.defaults = defaults
    self.system = system
  }

  // Cache denial so dragging windows never polls TCC. A positive hint still needs a fresh preflight.
  @ObservationIgnored private var mayCapture = false

  func prepareAutomaticDetection() {
    mayCapture = system.canCapture()
  }

  func canDetectAutomatically() -> Bool {
    guard mayCapture, flow.page == nil else { return false }
    prepareAutomaticDetection()
    return mayCapture
  }

  /// Calls `onGranted` when SubMist may capture the screen, at once if it already may. Otherwise shows the guide, which
  /// ends in `onGranted`, in `onFallbackToManualDraw`, or in neither when the user puts it off.
  func ensure(onGranted: @escaping () -> Void, onFallbackToManualDraw: @escaping () -> Void) {
    self.onGranted = onGranted
    onDrawManually = onFallbackToManualDraw
    mayCapture = system.canCapture()
    let access = ScreenCaptureAccess(
      canCapture: mayCapture, hasRequested: defaults.bool(forKey: Self.requestedKey),
      hasRequestedThisRun: hasRequestedThisRun)
    send(.detectionWanted(access))
  }

  /// What the buttons of the guide call.
  func send(_ event: ScreenCapturePermissionFlow.Event) {
    for effect in flow.handle(event) {
      switch effect {
      case .showGuide: showGuide()
      case .closeGuide:
        // Not `close()`: the delegate would report a dismissal and drop what is about to be called.
        window?.orderOut(nil)
        window = nil
      case .requestAccess:
        defaults.set(true, forKey: Self.requestedKey)
        hasRequestedThisRun = true
        send(.requestReturned(granted: system.requestAccess()))
      case .openSettings: system.openSettings()
      case .detectSubtitles:
        mayCapture = true
        onGranted?()
      case .drawManually: onDrawManually?()
      }
    }
    if flow.page == nil {
      onGranted = nil
      onDrawManually = nil
    }
  }

  func updateWindowTitle() {
    window?.title = preferences.localized("Screen Recording Permission")
  }

  func windowWillClose(_ notification: Notification) {
    send(.dismissed)
  }

  private func showGuide() {
    let window = window ?? makeWindow()
    self.window = window
    updateWindowTitle()
    NSApp.activate()
    window.orderFrontRegardless()
    window.makeKeyAndOrderFront(nil)
  }

  private func makeWindow() -> NSWindow {
    let controller = NSHostingController(rootView: ScreenCaptureGuide(permission: self, preferences: preferences))
    // The pages differ in height.
    controller.sizingOptions = .preferredContentSize
    let window = NSWindow(contentViewController: controller)
    window.styleMask = [.titled, .closable]
    window.isReleasedWhenClosed = false
    // Detection is asked for while watching, so the guide has to appear over a full screen video, not on the desktop.
    window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    window.delegate = self
    // SwiftUI would size the window only later, and centring it while empty leaves it off to the right.
    window.setContentSize(controller.view.fittingSize)
    window.center()
    return window
  }
}
