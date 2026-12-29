import AppKit
import Observation
import SubMistCore

/// Owns all blurs and keeps them in step with the windows on screen.
@MainActor
@Observable
final class BlurManager {
  private(set) var blurs: [AppBlur] = []
  private(set) var profiles = AppProfileStore()
  private(set) var profileFileError = false
  @ObservationIgnored private var profileFile: ProfileFile?
  @ObservationIgnored private var pendingRestore: NSRunningApplication?
  @ObservationIgnored private let browser: BrowserAccess
  @ObservationIgnored private var lookup: Task<Void, Never>?
  @ObservationIgnored private var pendingProfile: SavedAppProfile?
  private(set) var permissions: [pid_t: Bool] = [:]
  var rememberWebsites: Bool {
    didSet {
      defaults.set(rememberWebsites, forKey: "rememberWebsites")
      if !rememberWebsites {
        permissions.removeAll()
        for blur in blurs where blur.domain != nil { detach(blur) }
      }
      restoreFrontApp()
    }
  }
  var isEnabled = true {
    didSet {
      if !isEnabled {
        endAllPeeks()
        cancelSubtitleDetection()
      }
      refresh()
    }
  }
  private(set) var isPeeking = false
  private(set) var isDetectingSubtitles = false
  private(set) var hotKeyBindings: HotKeyBindings
  private(set) var hotKeyIssues: [HotKeyAction: HotKeyIssue] = [:]

  var defaultResizeBehavior: ResizeBehavior {
    didSet {
      defaults.set(defaultResizeBehavior.rawValue, forKey: "defaultResizeBehavior")
      if defaultResizeBehavior == .redetect { screenCapture.prepareAutomaticDetection() }
      for blur in blurs { applyResizeBehavior(to: blur) }
      refresh()
    }
  }

  private func applyResizeBehavior(to blur: AppBlur) {
    blur.resizeBehavior = blur.profileID.flatMap { profiles[$0]?.resizeBehavior } ?? defaultResizeBehavior
  }

  var style: BlurStyle {
    didSet {
      defaults.set(style.rawValue, forKey: "style")
      refresh()
    }
  }
  var strength: BlurStrength {
    didSet {
      defaults.set(strength.rawValue, forKey: "strength")
      refresh()
    }
  }
  /// Hover toolbar position, dwell time and animation speed for every blur.
  var toolbarPreferences: ToolbarPreferences {
    didSet {
      guard toolbarPreferences != oldValue else { return }
      defaults.set(toolbarPreferences.alignment.rawValue, forKey: "toolbarAlignment")
      defaults.set(toolbarPreferences.hoverDelay.rawValue, forKey: "toolbarHoverDelay")
      defaults.set(toolbarPreferences.animationSpeed.rawValue, forKey: "toolbarAnimationSpeed")
      for blur in blurs { blur.toolbarPreferences = toolbarPreferences }
    }
  }
  var subtitleMaskLanguage: SubtitleMaskLanguage {
    didSet {
      guard subtitleMaskLanguage != oldValue else { return }
      defaults.set(subtitleMaskLanguage.rawValue, forKey: "subtitleMaskLanguage")
      if !isDetectingSubtitles {
        reapplySubtitleMaskLanguageIfAvailable()
      }
    }
  }

  /// Geometry-only cache of the latest OCR line layout for one player window (never stores text or images).
  private struct CachedSubtitleLines {
    weak var blur: AppBlur?
    var windowID: Int
    var owner: Int
    var lines: [SubtitleLineCluster]
    var needsConfirmation: Bool
  }

  static var isGlassAvailable: Bool {
    if #available(macOS 26, *) { true } else { false }
  }

  var effectiveStyle: BlurStyle {
    style.available(glass: Self.isGlassAvailable, gaussian: PrivateGaussian.isAvailable)
  }

  @ObservationIgnored let picker = AreaPicker()
  @ObservationIgnored let screenCapture: ScreenCapturePermission
  @ObservationIgnored private let subtitleOCR: SubtitleOCR
  @ObservationIgnored private(set) var statusPanel: DetectionStatusPanel!
  @ObservationIgnored private var detectionTask: Task<Void, Never>?
  @ObservationIgnored private weak var scanningBlur: AppBlur?
  @ObservationIgnored private weak var statusAnchorBlur: AppBlur?
  @ObservationIgnored private var statusAnchorWindowID: Int?
  @ObservationIgnored private var statusAnchorPlayerFrame: Rect?
  @ObservationIgnored private var lastDetectionWindowID: Int?
  @ObservationIgnored private var lastDetectionOwner: Int?
  @ObservationIgnored private var lastDetectedLines: CachedSubtitleLines?
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let onHotKeyIssues: (@MainActor ([HotKeyIssue]) -> Void)?
  @ObservationIgnored private var hotKeys: HotKeys?
  @ObservationIgnored private var hotKeysSuspended = false
  @ObservationIgnored private var peekState = PeekState()
  @ObservationIgnored private var timer: Timer?
  @ObservationIgnored private var fastUntil = Date.distantPast
  @ObservationIgnored private var observers: [Any] = []

  init(
    screenCapture: ScreenCapturePermission, defaults: UserDefaults = .standard, profileFile: ProfileFile? = nil,
    browser: BrowserAccess = BrowserAccess(),
    subtitleOCR: SubtitleOCR = SubtitleOCR(),
    onHotKeyIssues: (@MainActor ([HotKeyIssue]) -> Void)? = nil
  ) {
    self.screenCapture = screenCapture
    self.defaults = defaults
    self.browser = browser
    self.subtitleOCR = subtitleOCR
    rememberWebsites = defaults.bool(forKey: "rememberWebsites")
    self.onHotKeyIssues = onHotKeyIssues
    defaultResizeBehavior = defaults.string(forKey: "defaultResizeBehavior").flatMap(ResizeBehavior.init) ?? .proportional
    style = defaults.string(forKey: "style").flatMap(BlurStyle.init) ?? .glass
    strength = defaults.string(forKey: "strength").flatMap(BlurStrength.init) ?? .medium
    subtitleMaskLanguage = defaults.string(forKey: "subtitleMaskLanguage").flatMap(SubtitleMaskLanguage.init) ?? .all
    toolbarPreferences = ToolbarPreferences(
      alignment: defaults.string(forKey: "toolbarAlignment").flatMap(ToolbarAlignment.init) ?? .default,
      hoverDelay: defaults.string(forKey: "toolbarHoverDelay").flatMap(ToolbarHoverDelay.init) ?? .default,
      animationSpeed: defaults.string(forKey: "toolbarAnimationSpeed").flatMap(ToolbarAnimationSpeed.init) ?? .default)
    hotKeyBindings = HotKeys.loadBindings(from: defaults)
    statusPanel = DetectionStatusPanel(
      preferences: screenCapture.preferences,
      onRetry: { [weak self] in self?.retrySubtitleDetection() },
      onDrawManually: { [weak self] in
        self?.statusPanel.hide(immediate: true)
        self?.drawArea()
      },
      onBlurAllLanguages: { [weak self] in
        guard let self else { return }
        if self.subtitleMaskLanguage != .all {
          self.subtitleMaskLanguage = .all
        } else {
          self.reapplySubtitleMaskLanguageIfAvailable()
        }
      }
    )
    if let profileFile {
      do {
        profiles = try profileFile.load()
        self.profileFile = profileFile
      } catch {
        // Never overwrite a newer or damaged file with this session's changes.
        profileFileError = true
      }
    }
    if defaultResizeBehavior == .redetect || (profiles.apps + profiles.websites).contains(where: { $0.resizeBehavior == .redetect }) {
      screenCapture.prepareAutomaticDetection()
    }
    let center = NSWorkspace.shared.notificationCenter
    for name in [
      NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification,
      NSWorkspace.didTerminateApplicationNotification, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
    ] {
      observers.append(
        center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.restoreFrontApp() }
        })
    }
    // Clicks and drags in other apps are when windows move or change order. Watching the mouse needs no permission.
    if let monitor = NSEvent.addGlobalMonitorForEvents(
      matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp],
      handler: { [weak self] event in
        MainActor.assumeIsolated {
          guard let self else { return }
          self.hurry()
          if event.type == .leftMouseDown {
            self.forwardPointerClick()
          }
        }
      })
    {
      observers.append(monitor)
    }
    // Mouse movement fires only while the user actually moves the pointer, so idle video playback uses zero extra CPU.
    if let moveMonitor = NSEvent.addGlobalMonitorForEvents(
      matching: [.mouseMoved],
      handler: { [weak self] _ in
        MainActor.assumeIsolated { self?.forwardPointerMove() }
      })
    {
      observers.append(moveMonitor)
    }
    // Local monitors catch pointer movement and clicks over our own toolbar, popover, and adjust panels.
    if let localMonitor = NSEvent.addLocalMonitorForEvents(
      matching: [.mouseMoved, .leftMouseDown],
      handler: { [weak self] event in
        MainActor.assumeIsolated {
          guard let self else { return }
          if event.type == .mouseMoved {
            self.forwardPointerMove()
          } else if event.type == .leftMouseDown {
            self.forwardPointerClick()
          }
        }
        return event
      })
    {
      observers.append(localMonitor)
    }
    setupHotKeys()
    restoreFrontApp()
  }

  func drawArea() {
    for blur in blurs { blur.cancelResizeDetection() }
    cancelSubtitleDetection()
    for blur in blurs where blur.isAdjusting { blur.isAdjusting = false }
    picker.begin { [weak self] area in
      guard let self, let area else { return }
      add(area, animatedFromSelection: true)
    }
  }

  /// The way in for subtitle detection (#14), and the only thing that may ask for a permission. Runs `onGranted` once
  /// SubMist may capture the screen. Until then it explains why, and offers drawing by hand instead.
  func ensureScreenCapturePermissionForOCR(onGranted: @escaping () -> Void, onFallbackToManualDraw: (() -> Void)? = nil) {
    screenCapture.ensure(onGranted: onGranted, onFallbackToManualDraw: onFallbackToManualDraw ?? { [weak self] in self?.drawArea() })
  }

  /// Checks screen recording permission, then samples multiple frames of the active player window to locate subtitles.
  /// If `blur` is provided (for example from the hover toolbar), rescans that blur's player while keeping subtitles covered.
  func detectSubtitles(for blur: AppBlur? = nil) {
    for item in blurs { item.cancelResizeDetection() }
    let preferredWindowID = blur?.lastPlayerID
    let preferredOwner = blur?.owner
    ensureScreenCapturePermissionForOCR(
      onGranted: { [weak self] in
        self?.startSubtitleDetection(preferredBlur: blur, preferredWindowID: preferredWindowID, preferredOwner: preferredOwner)
      },
      onFallbackToManualDraw: { [weak self] in self?.drawArea() }
    )
  }

  func cancelSubtitleDetection(hideStatus: Bool = true) {
    detectionTask?.cancel()
    detectionTask = nil
    isDetectingSubtitles = false
    scanningBlur?.isScanning = false
    scanningBlur = nil
    if hideStatus {
      statusPanel.hide(immediate: true)
      statusAnchorBlur = nil
      statusAnchorWindowID = nil
      statusAnchorPlayerFrame = nil
    }
  }

  private func retrySubtitleDetection() {
    for blur in blurs { blur.cancelResizeDetection() }
    let preferredBlur = blurs.first { $0.owner == lastDetectionOwner && $0.lastPlayerID == lastDetectionWindowID }
    let windowID = preferredBlur?.lastPlayerID ?? lastDetectionWindowID
    let owner = preferredBlur?.owner ?? lastDetectionOwner
    ensureScreenCapturePermissionForOCR(
      onGranted: { [weak self] in
        self?.startSubtitleDetection(preferredBlur: preferredBlur, preferredWindowID: windowID, preferredOwner: owner)
      },
      onFallbackToManualDraw: { [weak self] in self?.drawArea() }
    )
  }

  private func startSubtitleDetection(preferredBlur: AppBlur?, preferredWindowID: Int?, preferredOwner: Int?) {
    cancelSubtitleDetection(hideStatus: false)
    for blur in blurs where blur.isAdjusting { blur.isAdjusting = false }

    let ownPID = Int(getpid())
    let windows = WindowList.onScreen()
    guard
      let target = PlayerTracker.detectionTarget(
        preferredWindowID: preferredWindowID, preferredOwner: preferredOwner, ownOwner: ownPID, in: windows)
    else {
      lastDetectionWindowID = nil
      lastDetectionOwner = nil
      statusAnchorBlur = nil
      statusAnchorWindowID = nil
      statusAnchorPlayerFrame = nil
      let screen = fallbackScreenRect()
      let anchorBar = RelativeArea.defaultArea(in: screen)
      statusPanel.show(
        state: .notFound, bar: anchorBar, screen: screen, playerBounds: screen,
        autoDismissAfter: DetectionStatusPanel.notFoundDismissDelay)
      refresh()
      return
    }

    lastDetectionWindowID = target.id
    lastDetectionOwner = target.owner

    // Only reuse an existing blur if it is already tracking this exact target window.
    // When an app has another window in front (e.g. a second browser window), scan the new window and replace the blur on success.
    let existingBlur: AppBlur? =
      if let preferredBlur, blurs.contains(where: { $0 === preferredBlur }), preferredBlur.lastPlayerID == target.id {
        preferredBlur
      } else {
        blurs.first { $0.owner == target.owner && $0.lastPlayerID == target.id }
      }

    let anchorBar: Rect
    let anchorScreen: Rect
    if let existingBlur {
      isEnabled = true
      existingBlur.isShown = true
      existingBlur.isAdjusting = false
      existingBlur.isScanning = true
      scanningBlur = existingBlur
      statusAnchorBlur = existingBlur
      statusAnchorWindowID = existingBlur.lastPlayerID
      statusAnchorPlayerFrame = target.frame
      refresh()
      anchorBar = existingBlur.visibleArea
      anchorScreen = existingBlur.toolbarScreen()
    } else {
      statusAnchorBlur = nil
      statusAnchorWindowID = target.id
      statusAnchorPlayerFrame = target.frame
      anchorBar = RelativeArea.defaultArea(in: target.frame)
      anchorScreen = screenRectForStatus(bar: anchorBar, playerFrame: target.frame)
    }

    statusPanel.show(state: .scanning, bar: anchorBar, screen: anchorScreen, playerBounds: target.frame)
    refresh()
    isDetectingSubtitles = true

    let ocr = subtitleOCR
    let maskLanguage = subtitleMaskLanguage
    let targetOwner = target.owner
    let initialWindowID = target.id
    detectionTask = Task { @MainActor [weak self] in
      let result = await ocr.detect(maskLanguage: maskLanguage) { [weak self] in
        guard let self else { return nil }
        let liveWindows = WindowList.onScreen()
        let activeID = self.scanningBlur?.lastPlayerID ?? initialWindowID
        return liveWindows.first(where: { $0.id == activeID })
          ?? PlayerTracker.frontPlayer(owner: targetOwner, in: liveWindows)
      }
      guard let self, !Task.isCancelled else { return }
      self.isDetectingSubtitles = false
      self.scanningBlur?.isScanning = false
      self.scanningBlur = nil
      self.detectionTask = nil
      self.finishSubtitleDetection(result: result, initialTarget: target, existingBlur: existingBlur)
    }
  }

  private func finishSubtitleDetection(result: SubtitleDetectionResult?, initialTarget: WindowSnapshot, existingBlur: AppBlur?) {
    let liveWindows = WindowList.onScreen()
    let trackedID = existingBlur?.lastPlayerID ?? initialTarget.id
    let livePlayer =
      liveWindows.first(where: { $0.id == trackedID })
      ?? PlayerTracker.frontPlayer(owner: initialTarget.owner, in: liveWindows)
      ?? initialTarget

    guard let result else {
      lastDetectedLines = nil
      showDetectionFailure(.notFound, livePlayer: livePlayer, existingBlur: existingBlur)
      return
    }

    lastDetectedLines = CachedSubtitleLines(
      blur: nil,
      windowID: livePlayer.id,
      owner: livePlayer.owner,
      lines: result.lines,
      needsConfirmation: result.needsConfirmation
    )
    let playerSize = Size(width: livePlayer.frame.width, height: livePlayer.frame.height)
    let selection = result.selection(for: subtitleMaskLanguage, playerSize: playerSize)
    applySubtitleMaskSelection(
      selection,
      needsConfirmation: result.needsConfirmation,
      livePlayer: livePlayer,
      existingBlur: existingBlur,
      liveWindows: liveWindows
    )
  }

  private func reapplySubtitleMaskLanguageIfAvailable() {
    guard var cached = lastDetectedLines else { return }
    let liveWindows = WindowList.onScreen()

    // Prefer the tracked AppBlur when still attached so fullscreen window-ID replacements,
    // Space switches, and hidden blurs still adopt the newly selected language seamlessly.
    if let blur = cached.blur, blurs.contains(where: { $0 === blur }) {
      guard blur.isRunning else {
        lastDetectedLines = nil
        return
      }
      cached.windowID = blur.lastPlayerID
      lastDetectedLines = cached
      let livePlayer =
        liveWindows.first(where: { $0.id == blur.lastPlayerID })
        ?? WindowSnapshot(id: blur.lastPlayerID, owner: blur.owner, frame: blur.currentPlayerFrame, isNormalLevel: true)
      let playerSize = Size(width: livePlayer.frame.width, height: livePlayer.frame.height)
      let selection = SubtitleDetector.selectMask(for: subtitleMaskLanguage, in: cached.lines, playerSize: playerSize)
      let isVisibleOnScreen =
        isEnabled && blur.isShown && blur.panel.isVisible && liveWindows.contains(where: { $0.id == blur.lastPlayerID })

      switch selection {
      case .matched(let area, _, _):
        if isVisibleOnScreen {
          applySubtitleMaskSelection(
            selection, needsConfirmation: false, livePlayer: livePlayer, existingBlur: blur, liveWindows: liveWindows)
        } else {
          blur.updateAreaSilently(area)
        }
      case .languageNotFound:
        if isVisibleOnScreen {
          showDetectionFailure(.languageNotFound(subtitleMaskLanguage), livePlayer: livePlayer, existingBlur: blur)
        }
      }
      return
    }

    // No blur exists yet (for example right after `.languageNotFound`): locate the player window if on screen.
    guard isProcessRunning(cached.owner) else {
      lastDetectedLines = nil
      return
    }
    guard
      let livePlayer =
        liveWindows.first(where: { $0.id == cached.windowID })
        ?? PlayerTracker.frontPlayer(owner: cached.owner, in: liveWindows)
    else {
      // Player may be on another Space or minimised; retain geometry cache until it returns or quits.
      return
    }
    guard lastDetectionWindowID == cached.windowID || lastDetectionOwner == cached.owner else { return }
    cached.windowID = livePlayer.id
    lastDetectedLines = cached
    let playerSize = Size(width: livePlayer.frame.width, height: livePlayer.frame.height)
    let selection = SubtitleDetector.selectMask(for: subtitleMaskLanguage, in: cached.lines, playerSize: playerSize)
    applySubtitleMaskSelection(
      selection,
      needsConfirmation: cached.needsConfirmation,
      livePlayer: livePlayer,
      existingBlur: nil,
      liveWindows: liveWindows
    )
  }

  private func isProcessRunning(_ owner: Int) -> Bool {
    if let app = NSRunningApplication(processIdentifier: pid_t(owner)) {
      return !app.isTerminated
    }
    return kill(pid_t(owner), 0) == 0 || errno == EPERM
  }

  private func applySubtitleMaskSelection(
    _ selection: SubtitleMaskSelection,
    needsConfirmation: Bool,
    livePlayer: WindowSnapshot,
    existingBlur: AppBlur?,
    liveWindows: [WindowSnapshot]
  ) {
    switch selection {
    case .languageNotFound:
      if let blur = existingBlur, blurs.contains(where: { $0 === blur }), blur.lastPlayerID == livePlayer.id {
        lastDetectedLines?.blur = blur
        lastDetectedLines?.windowID = blur.lastPlayerID
      }
      showDetectionFailure(.languageNotFound(subtitleMaskLanguage), livePlayer: livePlayer, existingBlur: existingBlur)
    case .matched(let area, _, _):
      let confirmNotice =
        needsConfirmation
        ? screenCapture.preferences.localized("Text did not change — confirm position")
        : nil

      if let blur = existingBlur, blurs.contains(where: { $0 === blur }), blur.lastPlayerID == livePlayer.id {
        lastDetectedLines?.blur = blur
        lastDetectedLines?.windowID = blur.lastPlayerID
        statusAnchorBlur = blur
        statusAnchorWindowID = blur.lastPlayerID
        statusAnchorPlayerFrame = blur.currentPlayerFrame
        if let confirmNotice {
          statusPanel.hide(immediate: true)
          blur.animateToArea(area, enterAdjustWithNotice: confirmNotice)
          AccessibilityNotification.Announcement(confirmNotice).post()
        } else {
          blur.animateToArea(area)
          statusPanel.show(
            state: .found, bar: blur.visibleArea, screen: blur.toolbarScreen(), playerBounds: blur.currentPlayerFrame,
            autoDismissAfter: DetectionStatusPanel.foundDismissDelay)
        }
      } else {
        let blur = createBlur(for: livePlayer, relativeArea: area, in: liveWindows)
        lastDetectedLines?.blur = blur
        lastDetectedLines?.windowID = blur.lastPlayerID
        statusAnchorBlur = blur
        statusAnchorWindowID = blur.lastPlayerID
        statusAnchorPlayerFrame = blur.currentPlayerFrame
        blur.panel.animateFromSelection()
        if let confirmNotice {
          statusPanel.hide(immediate: true)
          blur.enterAdjustMode(notice: confirmNotice)
          AccessibilityNotification.Announcement(confirmNotice).post()
        } else {
          statusPanel.show(
            state: .found, bar: blur.visibleArea, screen: blur.toolbarScreen(), playerBounds: blur.currentPlayerFrame,
            autoDismissAfter: DetectionStatusPanel.foundDismissDelay)
        }
      }
    }
  }

  private func showDetectionFailure(_ state: DetectionStatusPanel.State, livePlayer: WindowSnapshot, existingBlur: AppBlur?) {
    let anchorBar: Rect
    let anchorScreen: Rect
    if let existingBlur, blurs.contains(where: { $0 === existingBlur }), existingBlur.lastPlayerID == livePlayer.id,
      existingBlur.panel.isVisible
    {
      statusAnchorBlur = existingBlur
      statusAnchorWindowID = existingBlur.lastPlayerID
      statusAnchorPlayerFrame = existingBlur.currentPlayerFrame
      anchorBar = existingBlur.visibleArea
      anchorScreen = existingBlur.toolbarScreen()
    } else {
      statusAnchorBlur = nil
      statusAnchorWindowID = livePlayer.id
      statusAnchorPlayerFrame = livePlayer.frame
      anchorBar = RelativeArea.defaultArea(in: livePlayer.frame)
      anchorScreen = screenRectForStatus(bar: anchorBar, playerFrame: livePlayer.frame)
    }
    statusPanel.show(
      state: state, bar: anchorBar, screen: anchorScreen, playerBounds: livePlayer.frame,
      autoDismissAfter: DetectionStatusPanel.notFoundDismissDelay)
    refresh()
  }

  private func fallbackScreenRect() -> Rect {
    let matched =
      NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
      ?? NSScreen.main
      ?? NSScreen.screens.first
    guard let matched else { return Rect(x: 0, y: 0, width: 1920, height: 1080) }
    return Rect(appKit: matched.visibleFrame)
  }

  private func screenRectForStatus(bar: Rect, playerFrame: Rect) -> Rect {
    let screens = NSScreen.screens
    let center = Point(x: bar.midX, y: bar.midY)
    let matched =
      screens.first { Rect(appKit: $0.frame).contains(center) }
      ?? screens.first { Rect(appKit: $0.frame).overlaps(bar) }
      ?? NSScreen.main
      ?? screens.first
    guard let matched else { return Rect(x: 0, y: 0, width: 1920, height: 1080) }
    let full = Rect(appKit: matched.frame)
    let visible = Rect(appKit: matched.visibleFrame)
    let coversMenuBar = playerFrame.y <= full.y + 2 && playerFrame.height >= full.height - 2
    return coversMenuBar ? full : visible
  }

  func toggleEnabled() {
    isEnabled.toggle()
  }

  func beginPeek(source: PeekSource) {
    guard isEnabled, !blurs.isEmpty else { return }
    if peekState.begin(source) {
      isPeeking = peekState.isPeeking
      applyPeek()
    }
  }

  func endPeek(source: PeekSource) {
    if peekState.end(source) {
      isPeeking = peekState.isPeeking
      applyPeek()
    }
  }

  func endAllPeeks() {
    hotKeys?.cancelPeek()
    if peekState.clear() {
      isPeeking = peekState.isPeeking
      applyPeek()
    }
  }

  func hotKey(for action: HotKeyAction) -> HotKey? {
    hotKeyBindings[action]
  }

  func hotKeyDisplayString(for action: HotKeyAction) -> String? {
    hotKeyBindings[action].map { HotKeys.displayString(for: $0) }
  }

  func hotKeyCarbonID(for action: HotKeyAction) -> UInt32? {
    hotKeys?.carbonID(for: action)
  }

  func unregisterHotKeys() {
    hotKeysSuspended = false
    hotKeys?.unregisterAll()
  }

  /// Temporarily suspends registered global shortcuts while the user records a new shortcut in Settings,
  /// so pressing an existing SubMist shortcut is captured instead of triggering the action.
  func setHotKeysSuspended(_ suspended: Bool) {
    guard suspended != hotKeysSuspended else { return }
    hotKeysSuspended = suspended
    if suspended {
      hotKeys?.unregisterAll()
    } else {
      hotKeyIssues = hotKeys?.apply(hotKeyBindings) ?? [:]
    }
  }

  /// Updates the shortcut for `action`. When the candidate is invalid or conflicts with another action,
  /// macOS, or another app, the existing working binding and saved preferences are left untouched.
  @discardableResult
  func setHotKey(_ hotKey: HotKey?, for action: HotKeyAction, notify: Bool = true) -> HotKeyIssue? {
    if hotKeysSuspended { setHotKeysSuspended(false) }
    if let issue = hotKeys?.set(hotKey, for: action, in: hotKeyBindings) {
      if hotKeyBindings[action] != nil && hotKeys?.isRegistered(action) != true {
        hotKeyIssues[action] = issue
      }
      if notify { notifyHotKeyIssues([issue]) }
      return issue
    }
    hotKeyBindings[action] = hotKey
    HotKeys.saveBindings(hotKeyBindings, to: defaults)
    hotKeyIssues.removeValue(forKey: action)
    return nil
  }

  func resetHotKeys(notify: Bool = true) {
    hotKeysSuspended = false
    hotKeyBindings = .standard
    HotKeys.saveBindings(hotKeyBindings, to: defaults)
    hotKeyIssues = hotKeys?.apply(hotKeyBindings) ?? [:]
    if notify { notifyHotKeyIssues(orderedHotKeyIssues()) }
  }

  func setShown(_ shown: Bool, for blur: AppBlur) {
    blur.isShown = shown
    if !shown { blur.isAdjusting = false }
    refresh()
  }

  func setAdjusting(_ adjusting: Bool, for blur: AppBlur) {
    blur.isAdjusting = adjusting
    if adjusting { blur.isShown = true }
    refresh()
  }

  func remove(_ blur: AppBlur) {
    if let id = blur.profileID {
      deleteProfile(id)
    } else {
      detach(blur)
    }
  }

  func deleteProfile(_ id: String) {
    for blur in blurs where blur.profileID == id { detach(blur) }
    profiles.remove(id)
    persist()
    restoreFrontApp()
  }

  func editProfile(_ id: String, change: (inout SavedAppProfile) -> Void) {
    guard var profile = profiles[id] else { return }
    let previousBehavior = profile.resizeBehavior
    change(&profile)
    if previousBehavior != profile.resizeBehavior && profile.resizeBehavior == .redetect {
      screenCapture.prepareAutomaticDetection()
    }
    profiles.save(profile)
    persist()
    if let blur = blurs.first(where: { $0.profileID == id }) {
      applyResizeBehavior(to: blur)
      refresh()
      if blur.style != profile.style { blur.style = profile.style }
      if blur.strength != profile.strength { blur.strength = profile.strength }
      if blur.isShown != profile.isEnabled { setShown(profile.isEnabled, for: blur) }
    } else {
      restoreFrontApp()
    }
  }

  private func persist() {
    guard let profileFile else { return }
    do {
      try profileFile.write(profiles)
      profileFileError = false
    } catch {
      profileFileError = true
    }
  }

  private func save(_ blur: AppBlur) {
    guard let id = blur.bundleIdentifier else { return }
    var profile = SavedAppProfile(
      bundleIdentifier: id, area: blur.area, style: blur.style, strength: blur.strength, isEnabled: blur.isShown, domain: blur.domain)
    profile.resizeBehavior = profiles[profile.id]?.resizeBehavior
    profile.referenceSize = blur.referenceSize
    guard profiles[profile.id] != profile else { return }
    profiles.save(profile)
    persist()
  }

  private func detach(_ blur: AppBlur) {
    if let cached = lastDetectedLines {
      // Only clear the cache when detaching the blur it actually belongs to, not an older window of the same app
      // being replaced inside `createBlur` right after scanning a newly focused window.
      let matchesBlur = cached.blur === blur || (cached.blur == nil && cached.windowID == blur.lastPlayerID)
      if matchesBlur { lastDetectedLines = nil }
    }
    if scanningBlur === blur {
      cancelSubtitleDetection(hideStatus: true)
    } else if statusAnchorBlur === blur {
      statusPanel.hide(immediate: true)
      statusAnchorBlur = nil
    }
    blur.onStateChange = nil
    blur.onManualAreaEdit = nil
    blur.onVisualFrameChange = nil
    blur.hide()
    blurs.removeAll { $0 === blur }
    if blurs.isEmpty { endAllPeeks() }
  }

  /// Blurs `area` of the window under it. One app has one blur, so drawing again replaces it.
  func add(_ area: Rect, animatedFromSelection: Bool = false) {
    let windows = WindowList.onScreen().filter { $0.owner != Int(getpid()) }
    guard let player = PlayerTracker.window(under: area, in: windows) else {
      NSSound.beep()
      return
    }
    if lastDetectedLines?.windowID == player.id || lastDetectedLines?.owner == player.owner {
      lastDetectedLines = nil
    }
    let relative = RelativeArea(area.clamped(within: player.frame), in: player.frame)
    let blur = createBlur(for: player, relativeArea: relative, in: windows)
    if animatedFromSelection { blur.panel.animateFromSelection() }
  }

  private func createBlur(for player: WindowSnapshot, relativeArea: RelativeArea, in windows: [WindowSnapshot]) -> AppBlur {
    let id = NSRunningApplication(processIdentifier: pid_t(player.owner))?.bundleIdentifier
    let pid = pid_t(player.owner)
    var domain: WebsiteDomain?
    if rememberWebsites, let id, browser.supports(id), permissions[pid] == true,
      PlayerTracker.frontBrowserPlayer(owner: player.owner, in: windows)?.id == player.id
    {
      domain = browser.read(pid, id).domain
    }
    let saved = id.flatMap { profiles.match($0, domain: domain) }
    for old in blurs where old.owner == player.owner || (id != nil && old.bundleIdentifier == id) { detach(old) }
    let blur = AppBlur(
      area: relativeArea, player: player, style: saved?.style ?? style, strength: saved?.strength ?? strength, domain: domain,
      toolbarPreferences: toolbarPreferences)
    attach(blur)
    save(blur)
    isEnabled = true
    if domain != nil { restoreFrontApp() }
    return blur
  }

  private func redetectAfterResize(_ blur: AppBlur) {
    guard !isDetectingSubtitles, picker.panels.isEmpty, screenCapture.canDetectAutomatically() else { return }
    let id = blur.lastPlayerID
    let size = blur.currentPlayerFrame.size
    let owner = blur.owner
    let currentPlayer: @MainActor () -> WindowSnapshot? = {
      WindowList.onScreen().first { $0.id == id && $0.owner == owner && $0.frame.size == size }
    }
    blur.resizeTask = Task { @MainActor [weak self, weak blur, subtitleOCR, subtitleMaskLanguage] in
      let result = await subtitleOCR.detect(maskLanguage: subtitleMaskLanguage, windowProvider: currentPlayer)
      guard !Task.isCancelled, let self, let blur, !isDetectingSubtitles, picker.panels.isEmpty,
        blur.panel.isVisible, !blur.isAdjusting, !isPeeking, currentPlayer() != nil,
        let result, !result.needsConfirmation,
        case .matched(let area, _, _) = result.selection(for: self.subtitleMaskLanguage, playerSize: size)
      else { return }
      lastDetectedLines = CachedSubtitleLines(blur: blur, windowID: id, owner: owner, lines: result.lines, needsConfirmation: false)
      blur.animateToArea(area)
    }
  }

  private func attach(_ blur: AppBlur) {
    applyResizeBehavior(to: blur)
    blur.onResizeSettled = { [weak self] in self?.redetectAfterResize($0) }
    blur.onStateChange = { [weak self, weak blur] in
      guard let self, let blur else { return }
      save(blur)
      refresh()
    }
    blur.onManualAreaEdit = { [weak self, weak blur] in
      guard let self, let blur, let cached = self.lastDetectedLines else { return }
      if cached.blur === blur || (cached.blur == nil && cached.windowID == blur.lastPlayerID) {
        self.lastDetectedLines = nil
      }
    }
    blur.onPeekChange = { [weak self] peeking in
      guard let self else { return }
      if peeking { beginPeek(source: .toolbar) } else { endPeek(source: .toolbar) }
    }
    blur.onRedrawRequested = { [weak self] in self?.drawArea() }
    blur.onDetectSubtitlesRequested = { [weak self, weak blur] in
      guard let self, let blur else { return }
      self.detectSubtitles(for: blur)
    }
    blur.onVisualFrameChange = { [weak self, weak blur] visible, playerFrame in
      guard let self, let blur, self.statusPanel.isVisible, self.statusAnchorBlur === blur else { return }
      self.statusPanel.reposition(bar: visible, screen: blur.toolbarScreen(), playerBounds: playerFrame)
    }
    blurs.append(blur)
  }

  var runningBrowsers: [NSRunningApplication] {
    NSWorkspace.shared.runningApplications.filter { $0.bundleIdentifier.map(browser.supports) == true }
  }

  func updateBrowserPermissions() {
    guard rememberWebsites else { return }
    for app in runningBrowsers {
      checkPermission(app, prompt: false)
    }
  }

  func requestAccess(_ app: NSRunningApplication) {
    checkPermission(app, prompt: true)
  }

  private func checkPermission(_ app: NSRunningApplication, prompt: Bool) {
    guard rememberWebsites, let id = app.bundleIdentifier, browser.supports(id) else { return }
    let pid = app.processIdentifier
    Task { [weak self, browser] in
      let granted = await Task.detached { browser.permission(pid, prompt) }.value
      guard let self, rememberWebsites, !app.isTerminated else { return }
      permissions[pid] = granted
      restoreFrontApp()
    }
  }

  private func restoreFrontApp() {
    // Activation must re-stack even an unchanged blur before a browser query or the next slow tick.
    defer { refresh() }
    lookup?.cancel()
    pendingRestore = nil
    pendingProfile = nil
    guard let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier else { return }
    guard rememberWebsites, browser.supports(id) else {
      restore(app, profile: profiles[id])
      return
    }
    let pid = app.processIdentifier
    let hasSites = profiles.websites.contains { $0.bundleIdentifier == id }
    if !hasSites { restore(app, profile: profiles[id]) }
    // Only the Settings button may prompt. Never put browser I/O on the window tracking timer.
    lookup = Task { [weak self, browser] in
      repeat {
        let requested = hasSites ? PlayerTracker.frontBrowserPlayer(owner: Int(pid), in: WindowList.onScreen())?.id : nil
        let (allowed, result) = await Task.detached {
          let allowed = browser.permission(pid, false)
          return (allowed, allowed && requested != nil ? browser.read(pid, id) : .page(nil))
        }.value
        guard !Task.isCancelled, app.isActive, !app.isTerminated else { return }
        if self?.permissions[pid] != allowed { self?.permissions[pid] = allowed }
        guard hasSites, let store = self?.profiles else { return }
        let front = PlayerTracker.frontBrowserPlayer(owner: Int(pid), in: WindowList.onScreen())?.id
        let tracked = self?.blurs.first { $0.owner == Int(pid) }?.lastPlayerID
        if !allowed || result.canRestore(requested: requested, front: front, tracked: tracked) {
          if self?.restore(app, profile: store.match(id, domain: result.domain)) == true { self?.refresh() }
        }
        guard allowed else { return }
        try? await Task.sleep(for: .seconds(2))
      } while !Task.isCancelled
    }
  }

  @discardableResult
  private func restore(_ app: NSRunningApplication, profile: SavedAppProfile?) -> Bool {
    var changed = false
    if let live = blurs.first(where: { $0.bundleIdentifier == app.bundleIdentifier && $0.isRunning }) {
      guard live.profileID != profile?.id else { return false }
      detach(live)
      changed = true
    }
    pendingRestore = profile?.isEnabled == true ? app : nil
    pendingProfile = profile
    return changed || pendingRestore != nil
  }

  private func restoreIfReady(_ windows: [WindowSnapshot]) {
    guard let app = pendingRestore, let profile = pendingProfile else { return }
    guard app.isActive, !blurs.contains(where: { $0.bundleIdentifier == app.bundleIdentifier }) else {
      pendingRestore = nil
      return
    }
    guard let player = PlayerTracker.frontPlayer(owner: Int(app.processIdentifier), in: windows) else { return }
    pendingRestore = nil
    attach(
      AppBlur(
        area: profile.area, player: player, style: profile.style, strength: profile.strength, domain: profile.domain,
        referenceSize: profile.referenceSize, toolbarPreferences: toolbarPreferences))
    if profile.referenceSize == nil, let blur = blurs.last { save(blur) }
  }

  func refresh() {
    fastUntil = Date().addingTimeInterval(0.4)
    tick()
  }

  private func forwardPointerMove() {
    guard isEnabled, !blurs.isEmpty, picker.panels.isEmpty else { return }
    let point = currentPointer()
    let now = ProcessInfo.processInfo.systemUptime
    for blur in blurs {
      blur.handlePointerMoved(point, now: now)
    }
  }

  private func forwardPointerClick() {
    guard !blurs.isEmpty, picker.panels.isEmpty else { return }
    let point = currentPointer()
    let now = ProcessInfo.processInfo.systemUptime
    for blur in blurs {
      blur.handlePointerClicked(point, now: now)
    }
  }

  private func currentPointer() -> Point {
    let origin = Rect(appKit: NSRect(origin: NSEvent.mouseLocation, size: .zero))
    return Point(x: origin.x, y: origin.y)
  }

  private func setupHotKeys() {
    let controller = HotKeys(
      onToggleBlur: { [weak self] in self?.toggleEnabled() },
      onPeekChange: { [weak self] peeking in
        guard let self else { return }
        if peeking { beginPeek(source: .hotKey) } else { endPeek(source: .hotKey) }
      },
      onDrawArea: { [weak self] in self?.drawArea() },
      onDetectSubtitles: { [weak self] in self?.detectSubtitles() })
    hotKeys = controller
    hotKeyIssues = controller.apply(hotKeyBindings)
    notifyHotKeyIssues(orderedHotKeyIssues())
  }

  private func orderedHotKeyIssues() -> [HotKeyIssue] {
    HotKeyAction.allCases.compactMap { hotKeyIssues[$0] }
  }

  private func notifyHotKeyIssues(_ issues: [HotKeyIssue]) {
    guard !issues.isEmpty, let onHotKeyIssues else { return }
    Task { @MainActor in onHotKeyIssues(issues) }
  }

  private func applyPeek() {
    for blur in blurs { blur.setPeeking(isPeeking) }
  }

  private func hurry() {
    guard !blurs.isEmpty else { return }
    let wasSlow = fastUntil < Date()
    fastUntil = Date().addingTimeInterval(0.4)
    if wasSlow { tick() }
  }

  private func tick() {
    timer?.invalidate()
    timer = nil
    for blur in blurs where !blur.isRunning { detach(blur) }
    guard !blurs.isEmpty || pendingRestore != nil || statusPanel.isVisible else { return }
    let windows = WindowList.onScreen()
    restoreIfReady(windows)
    var moved = false
    for blur in blurs where blur.update(windows: windows, enabled: isEnabled, peeking: isPeeking) {
      moved = true
    }
    if statusPanel.isVisible {
      if let anchor = statusAnchorBlur {
        let ownIDs = anchor.ownWindowIDs.union(statusPanel.ownWindowIDs)
        let blocked = OverlayStacking.isToolbarBlocked(
          windows: windows, player: anchor.lastPlayerID, ownWindowIDs: ownIDs, area: anchor.visibleArea,
          toolbar: statusPanel.visibleFrame)
        if !anchor.panel.isVisible || blocked {
          statusPanel.hide(immediate: true)
        } else {
          statusPanel.reposition(bar: anchor.visibleArea, screen: anchor.toolbarScreen(), playerBounds: anchor.currentPlayerFrame)
        }
      } else if let winID = statusAnchorWindowID {
        if let win = windows.first(where: { $0.id == winID }) {
          let bar = RelativeArea.defaultArea(in: win.frame)
          let blocked = OverlayStacking.isToolbarBlocked(
            windows: windows, player: win.id, ownWindowIDs: statusPanel.ownWindowIDs, area: bar, toolbar: statusPanel.visibleFrame)
          if blocked {
            statusPanel.hide(immediate: true)
          } else if win.frame != statusAnchorPlayerFrame {
            statusAnchorPlayerFrame = win.frame
            statusPanel.reposition(bar: bar, screen: screenRectForStatus(bar: bar, playerFrame: win.frame), playerBounds: win.frame)
          }
        } else {
          statusPanel.hide(immediate: true)
        }
      }
    }
    if moved { fastUntil = Date().addingTimeInterval(0.4) }
    // Nothing tells us when another app's window changes by itself, so look often while things change and rarely otherwise.
    let next = Timer(timeInterval: fastUntil > Date() ? 1.0 / 60 : 0.25, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated { self?.tick() }
    }
    RunLoop.main.add(next, forMode: .common)
    timer = next
  }
}
