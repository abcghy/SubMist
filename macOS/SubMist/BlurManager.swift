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
      if !isEnabled { endAllPeeks() }
      refresh()
    }
  }
  private(set) var isPeeking = false
  private(set) var hotKeyBindings: HotKeyBindings
  private(set) var hotKeyIssues: [HotKeyAction: HotKeyIssue] = [:]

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

  static var isGlassAvailable: Bool {
    if #available(macOS 26, *) { true } else { false }
  }

  var effectiveStyle: BlurStyle {
    style.available(glass: Self.isGlassAvailable, gaussian: PrivateGaussian.isAvailable)
  }

  @ObservationIgnored let picker = AreaPicker()
  @ObservationIgnored let screenCapture: ScreenCapturePermission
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
    onHotKeyIssues: (@MainActor ([HotKeyIssue]) -> Void)? = nil
  ) {
    self.screenCapture = screenCapture
    self.defaults = defaults
    self.browser = browser
    rememberWebsites = defaults.bool(forKey: "rememberWebsites")
    self.onHotKeyIssues = onHotKeyIssues
    style = defaults.string(forKey: "style").flatMap(BlurStyle.init) ?? .glass
    strength = defaults.string(forKey: "strength").flatMap(BlurStrength.init) ?? .medium
    hotKeyBindings = HotKeys.loadBindings(from: defaults)
    if let profileFile {
      do {
        profiles = try profileFile.load()
        self.profileFile = profileFile
      } catch {
        // Never overwrite a newer or damaged file with this session's changes.
        profileFileError = true
      }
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
    change(&profile)
    profiles.save(profile)
    persist()
    if let blur = blurs.first(where: { $0.profileID == id }) {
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
    let profile = SavedAppProfile(
      bundleIdentifier: id, area: blur.area, style: blur.style, strength: blur.strength, isEnabled: blur.isShown, domain: blur.domain)
    guard profiles[profile.id] != profile else { return }
    profiles.save(profile)
    persist()
  }

  private func detach(_ blur: AppBlur) {
    blur.onStateChange = nil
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
    let relative = RelativeArea(area.clamped(within: player.frame), in: player.frame)
    let blur = AppBlur(area: relative, player: player, style: saved?.style ?? style, strength: saved?.strength ?? strength, domain: domain)
    attach(blur)
    save(blur)
    isEnabled = true
    if domain != nil { restoreFrontApp() }
    if animatedFromSelection { blur.panel.animateFromSelection() }
  }

  private func attach(_ blur: AppBlur) {
    blur.onStateChange = { [weak self, weak blur] in
      guard let self, let blur else { return }
      save(blur)
      refresh()
    }
    blur.onPeekChange = { [weak self] peeking in
      guard let self else { return }
      if peeking { beginPeek(source: .toolbar) } else { endPeek(source: .toolbar) }
    }
    blur.onRedrawRequested = { [weak self] in self?.drawArea() }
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
        let tracked = self?.blurs.first { $0.owner == Int(pid) }?.lastPlayerID
        if !allowed || result.canRestore(requested: requested, owner: Int(pid), tracked: tracked, onScreen: WindowList.onScreen()) {
          let profile = store.match(id, domain: result.domain)
          let reattach = profile?.domain != nil && tracked != requested
          if self?.restore(app, profile: profile, reattach: reattach) == true { self?.refresh() }
        }
        guard allowed else { return }
        try? await Task.sleep(for: .seconds(2))
      } while !Task.isCancelled
    }
  }

  @discardableResult
  private func restore(_ app: NSRunningApplication, profile: SavedAppProfile?, reattach: Bool = false) -> Bool {
    var changed = false
    if let live = blurs.first(where: { $0.bundleIdentifier == app.bundleIdentifier && $0.isRunning }) {
      guard reattach || live.profileID != profile?.id else { return false }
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
    attach(AppBlur(area: profile.area, player: player, style: profile.style, strength: profile.strength, domain: profile.domain))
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
      onDrawArea: { [weak self] in self?.drawArea() })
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
    guard !blurs.isEmpty || pendingRestore != nil else { return }
    let windows = WindowList.onScreen()
    restoreIfReady(windows)
    var moved = false
    for blur in blurs where blur.update(windows: windows, enabled: isEnabled, peeking: isPeeking) {
      moved = true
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
