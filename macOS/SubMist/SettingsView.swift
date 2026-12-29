import AppKit
import Carbon.HIToolbox
import Observation
import ServiceManagement
import SubMistCore
import SwiftUI

enum SettingsTab: CaseIterable, Hashable {
  case general
  case style
  case shortcuts
  case apps

  @MainActor
  func title(_ preferences: AppPreferences) -> String {
    switch self {
    case .general: preferences.localized("General")
    case .style: preferences.localized("Style")
    case .shortcuts: preferences.localized("Shortcuts")
    case .apps: preferences.localized("Apps")
    }
  }

  var symbol: String {
    switch self {
    case .general: "gearshape"
    case .style: "slider.horizontal.3"
    case .shortcuts: "keyboard"
    case .apps: "macwindow"
    }
  }
}

/// Persists non-blur app settings (language and onboarding state) and resolves the active locale.
@MainActor
@Observable
final class AppPreferences {
  private static let languageKey = "appLanguage"
  private static let onboardingKey = "hasCompletedOnboarding"

  var language: AppLanguage {
    didSet {
      guard language != oldValue else { return }
      defaults.set(language.rawValue, forKey: Self.languageKey)
      if let override = language.appleLanguagesOverride {
        defaults.set(override, forKey: "AppleLanguages")
      } else {
        defaults.removeObject(forKey: "AppleLanguages")
      }
      onLanguageChange?()
    }
  }

  var hasCompletedOnboarding: Bool {
    didSet {
      defaults.set(hasCompletedOnboarding, forKey: Self.onboardingKey)
    }
  }

  let launchLanguage: AppLanguage
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored var onLanguageChange: (() -> Void)?

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    let saved = defaults.string(forKey: Self.languageKey).flatMap(AppLanguage.init) ?? .system
    language = saved
    launchLanguage = saved
    hasCompletedOnboarding = defaults.bool(forKey: Self.onboardingKey)
  }

  var locale: Locale {
    if let identifier = language.localeIdentifier {
      return Locale(identifier: identifier)
    }
    return .autoupdatingCurrent
  }

  /// Resolves the specific `.lproj` bundle for immediate runtime localization updates.
  var localizationBundle: Bundle {
    guard let identifier = language.localeIdentifier,
      let path = Bundle.main.path(forResource: identifier, ofType: "lproj"),
      let bundle = Bundle(path: path)
    else { return .main }
    return bundle
  }

  /// When English is explicitly chosen on a non-English macOS, Xcode omits `en.lproj` because English is the
  /// source language. Pointing lookup at an empty table falls back directly to the English source strings.
  var localizationTable: String? {
    if language == .english && Bundle.main.path(forResource: "en", ofType: "lproj") == nil {
      return "__SubMistSourceLanguage__"
    }
    return nil
  }

  var needsRestartForSystemLanguage: Bool {
    language == .system && launchLanguage != .system
  }

  func localized(_ key: String.LocalizationValue) -> String {
    String(localized: key, table: localizationTable, bundle: localizationBundle, locale: locale)
  }

  func completeOnboarding() {
    hasCompletedOnboarding = true
  }

  func resetOnboarding() {
    hasCompletedOnboarding = false
  }
}

/// Safe wrapper around `SMAppService.mainApp` so unsigned or non-bundled test builds degrade gracefully.
@MainActor
@Observable
final class LoginItemController {
  private(set) var status: SMAppService.Status = .notRegistered
  private(set) var lastFailureMessage: String?

  static var isBundledApp: Bool {
    Bundle.main.bundleURL.pathExtension == "app"
  }

  init() {
    refresh()
  }

  var isEnabled: Bool {
    status == .enabled
  }

  var requiresApproval: Bool {
    status == .requiresApproval
  }

  func refresh() {
    guard Self.isBundledApp else {
      status = .notFound
      return
    }
    status = SMAppService.mainApp.status
  }

  func setEnabled(_ enabled: Bool, preferences: AppPreferences) {
    lastFailureMessage = nil
    guard Self.isBundledApp else {
      status = .notFound
      lastFailureMessage = preferences.localized("Launch at login is only available when running the installed SubMist app.")
      return
    }
    do {
      if enabled {
        try SMAppService.mainApp.register()
      } else {
        try SMAppService.mainApp.unregister()
      }
    } catch {
      lastFailureMessage = preferences.localized(
        "Could not update Launch at Login. Move SubMist to Applications or manage it in System Settings.")
    }
    refresh()
  }

  func openSystemSettings() {
    SMAppService.openSystemSettingsLoginItems()
  }
}

/// Owns the Settings and First-Launch Guide windows so they never auto-open unexpectedly on macOS 14+.
@MainActor
final class AppWindows: NSObject, NSWindowDelegate {
  private let manager: BlurManager
  private let preferences: AppPreferences
  private let settingsState = SettingsWindowState()
  private(set) var settingsWindow: NSWindow?
  private var onboardingWindow: NSWindow?

  init(manager: BlurManager, preferences: AppPreferences) {
    self.manager = manager
    self.preferences = preferences
    super.init()
    preferences.onLanguageChange = { [weak self] in
      self?.updateWindowTitles()
    }
  }

  func openSettings(tab: SettingsTab? = nil) {
    if let tab { settingsState.selectedTab = tab }
    settingsState.columnVisibility = .all
    let window = settingsWindow ?? makeSettingsWindow()
    settingsWindow = window
    (window.contentViewController as? SettingsHostingController)?.restoreSidebar()
    window.title = settingsState.selectedTab.title(preferences)
    NSApp.activate()
    window.orderFrontRegardless()
    window.makeKeyAndOrderFront(nil)
  }

  func openOnboarding() {
    let window = onboardingWindow ?? makeOnboardingWindow()
    onboardingWindow = window
    window.title = preferences.localized("Welcome to SubMist")
    NSApp.activate()
    window.orderFrontRegardless()
    window.makeKeyAndOrderFront(nil)
  }

  func startDrawingFromSettings() {
    settingsWindow?.orderOut(nil)
    manager.drawArea()
  }

  func closeOnboarding() {
    onboardingWindow?.close()
  }

  func updateWindowTitles() {
    manager.screenCapture.updateWindowTitle()
    settingsWindow?.title = settingsState.selectedTab.title(preferences)
    onboardingWindow?.title = preferences.localized("Welcome to SubMist")
  }

  func windowWillClose(_ notification: Notification) {
    guard let window = notification.object as? NSWindow else { return }
    if window === onboardingWindow {
      preferences.completeOnboarding()
      onboardingWindow = nil
    } else if window === settingsWindow {
      manager.setHotKeysSuspended(false)
    }
  }

  private func makeSettingsWindow() -> NSWindow {
    let rootView = SettingsView(
      manager: manager,
      preferences: preferences,
      state: settingsState,
      onSelect: { [weak self] title in self?.settingsWindow?.title = title },
      onShowOnboarding: { [weak self] in self?.openOnboarding() },
      onDrawArea: { [weak self] in self?.startDrawingFromSettings() }
    )
    let controller = SettingsHostingController(rootView: rootView)
    // Keep the same window minimum across forms, independent of the toolbar's safe area.
    controller.sizingOptions.remove(.minSize)
    let window = NSWindow(contentViewController: controller)
    window.title = settingsState.selectedTab.title(preferences)
    window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
    window.toolbarStyle = .unified
    window.toolbar = NSToolbar(identifier: "Settings")
    window.titlebarSeparatorStyle = .none
    window.contentMinSize = SettingsView.minimumSize
    window.isReleasedWhenClosed = false
    window.delegate = self
    window.setContentSize(NSSize(width: 700, height: 580))
    window.center()
    return window
  }

  private func makeOnboardingWindow() -> NSWindow {
    let rootView = OnboardingView(
      manager: manager,
      preferences: preferences,
      onFinish: { [weak self] startDrawing in
        guard let self else { return }
        preferences.completeOnboarding()
        closeOnboarding()
        if startDrawing {
          manager.drawArea()
        }
      }
    )
    let controller = NSHostingController(rootView: rootView)
    let window = NSWindow(contentViewController: controller)
    window.title = preferences.localized("Welcome to SubMist")
    window.styleMask = [.titled, .closable]
    window.isReleasedWhenClosed = false
    window.delegate = self
    window.setContentSize(NSSize(width: 480, height: 370))
    window.center()
    return window
  }
}

private final class SettingsHostingController: NSHostingController<SettingsView> {
  override func viewDidLayout() {
    super.viewDidLayout()
    // SwiftUI can reset this when replacing the detail view.
    if let sidebar = sidebar(in: view), sidebar.canCollapse {
      sidebar.canCollapse = false
    }
  }

  func restoreSidebar() {
    // Divider drags can leave AppKit collapsed even when SwiftUI still reports both columns.
    if let sidebar = sidebar(in: view), sidebar.isCollapsed {
      sidebar.isCollapsed = false
    }
  }

  private func sidebar(in view: NSView) -> NSSplitViewItem? {
    if let split = view as? NSSplitView, let controller = split.delegate as? NSSplitViewController {
      return controller.splitViewItems.first { $0.behavior == .sidebar }
    }
    for child in view.subviews {
      if let item = sidebar(in: child) { return item }
    }
    return nil
  }
}

@MainActor
@Observable
final class SettingsWindowState {
  var columnVisibility: NavigationSplitViewVisibility = .all
  var selectedTab: SettingsTab = .general
}

struct SettingsView: View {
  static let minimumSize = NSSize(width: 620, height: 460)

  @Bindable var manager: BlurManager
  @Bindable var preferences: AppPreferences
  @Bindable var state: SettingsWindowState
  let onSelect: (String) -> Void
  let onShowOnboarding: () -> Void
  let onDrawArea: () -> Void

  var body: some View {
    NavigationSplitView(columnVisibility: $state.columnVisibility) {
      List(
        selection: Binding<SettingsTab?>(
          get: { state.selectedTab },
          set: { if let tab = $0 { state.selectedTab = tab } }
        )
      ) {
        ForEach(SettingsTab.allCases, id: \.self) { tab in
          Label(tab.title(preferences), systemImage: tab.symbol)
            .tag(tab)
        }
      }
      .listStyle(.sidebar)
      .navigationSplitViewColumnWidth(190)
      .toolbar(removing: .sidebarToggle)
    } detail: {
      detail.navigationTitle(state.selectedTab.title(preferences))
    }
    .frame(minWidth: Self.minimumSize.width, minHeight: Self.minimumSize.height)
    .onChange(of: state.columnVisibility) { _, visibility in
      if visibility != .all { state.columnVisibility = .all }
    }
    .onChange(of: state.selectedTab) { _, tab in onSelect(tab.title(preferences)) }
    .environment(\.locale, preferences.locale)
  }

  @ViewBuilder
  private var detail: some View {
    switch state.selectedTab {
    case .general:
      GeneralSettingsTab(manager: manager, preferences: preferences, onShowOnboarding: onShowOnboarding)
    case .style:
      StyleSettingsTab(manager: manager, preferences: preferences)
    case .shortcuts:
      ShortcutsSettingsTab(manager: manager, preferences: preferences)
    case .apps:
      AppsSettingsTab(manager: manager, preferences: preferences, onDrawArea: onDrawArea)
    }
  }
}

// MARK: - General Tab

private struct GeneralSettingsTab: View {
  @Bindable var manager: BlurManager
  @Bindable var preferences: AppPreferences
  let onShowOnboarding: () -> Void
  @State private var loginItem = LoginItemController()

  var body: some View {
    Form {
      Section {
        Toggle(
          preferences.localized("Launch SubMist at login"),
          isOn: Binding(
            get: { loginItem.isEnabled },
            set: { loginItem.setEnabled($0, preferences: preferences) }
          )
        )
        if loginItem.requiresApproval {
          HStack(alignment: .center, spacing: 8) {
            Text(preferences.localized("Approval is required in System Settings → Login Items."))
              .font(.caption)
              .foregroundStyle(.secondary)
            Spacer()
            Button(preferences.localized("Open Login Items…")) {
              loginItem.openSystemSettings()
            }
            .controlSize(.small)
          }
        }
        if let error = loginItem.lastFailureMessage {
          Text(error)
            .font(.caption)
            .foregroundStyle(.orange)
        }
        Picker(preferences.localized("Interface Language"), selection: $preferences.language) {
          Text(preferences.localized("Follow System")).tag(AppLanguage.system)
          Text(preferences.localized("English")).tag(AppLanguage.english)
          Text(preferences.localized("简体中文")).tag(AppLanguage.simplifiedChinese)
        }
        if preferences.needsRestartForSystemLanguage {
          Text(preferences.localized("Restart SubMist to fully restore the system language."))
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        HStack {
          Text(preferences.localized("Need a refresher on drawing a blur area?"))
            .foregroundStyle(.secondary)
          Spacer()
          Button(preferences.localized("Show Welcome Guide…"), action: onShowOnboarding)
            .fixedSize()
        }
      }

      Section(preferences.localized("Hover Toolbar")) {
        HoverToolbarSettings(selection: $manager.toolbarPreferences, preferences: preferences)
      }

      Section(preferences.localized("Subtitle Detection")) {
        ResizePicker(
          selection: Binding(get: { manager.defaultResizeBehavior }, set: { manager.defaultResizeBehavior = $0 ?? .proportional }),
          preferences: preferences, allowsDefault: false)
        SubtitleMaskLanguagePicker(selection: $manager.subtitleMaskLanguage, preferences: preferences)
        Text(
          preferences.localized(
            "When bilingual subtitles are detected, only the selected language is blurred regardless of top or bottom order.")
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      }
    }
    .formStyle(.grouped)
    .onAppear { loginItem.refresh() }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      loginItem.refresh()
    }
  }
}

// MARK: - Style Tab

private struct StyleSettingsTab: View {
  @Bindable var manager: BlurManager
  let preferences: AppPreferences

  private var styleBinding: Binding<BlurStyle> {
    Binding(
      get: { manager.effectiveStyle },
      set: { candidate in
        switch candidate {
        case .glass where !BlurManager.isGlassAvailable: return
        case .gaussian where !PrivateGaussian.isAvailable: return
        default: manager.style = candidate
        }
      }
    )
  }

  private var strengthIndexBinding: Binding<Double> {
    Binding(
      get: { Double(BlurStrength.allCases.firstIndex(of: manager.strength) ?? 1) },
      set: { newValue in
        let index = max(0, min(BlurStrength.allCases.count - 1, Int(newValue.rounded())))
        manager.strength = BlurStrength.allCases[index]
      }
    )
  }

  var body: some View {
    Form {
      Section(preferences.localized("Preview")) {
        StylePreviewCard(style: manager.effectiveStyle, strength: manager.strength, preferences: preferences)
          .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
      }

      Section(preferences.localized("Default Style for New Apps")) {
        Picker(preferences.localized("Style"), selection: styleBinding) {
          Text(preferences.localized("Glass"))
            .tag(BlurStyle.glass)
            .disabled(!BlurManager.isGlassAvailable)
          Text(preferences.localized("Gaussian Blur"))
            .tag(BlurStyle.gaussian)
            .disabled(!PrivateGaussian.isAvailable)
          Text(preferences.localized("Solid Black"))
            .tag(BlurStyle.solid)
        }
        .pickerStyle(.radioGroup)

        if !BlurManager.isGlassAvailable {
          Text(preferences.localized("Liquid Glass requires macOS 26 or later. Earlier versions fall back automatically."))
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        if !PrivateGaussian.isAvailable {
          Text(preferences.localized("Gaussian Blur is unavailable on this macOS version."))
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }

      if manager.effectiveStyle == .gaussian {
        Section(preferences.localized("Gaussian Strength")) {
          VStack(alignment: .leading, spacing: 6) {
            HStack {
              Text(preferences.localized("Strength"))
              Spacer()
              Text(localizedStrengthName(manager.strength))
                .foregroundStyle(.secondary)
            }
            Slider(value: strengthIndexBinding, in: 0...2, step: 1) {
              Text(preferences.localized("Strength"))
            }
            .labelsHidden()
            .accessibilityLabel(preferences.localized("Gaussian Blur Strength"))
            .accessibilityValue(localizedStrengthName(manager.strength))

            HStack {
              Text(preferences.localized("Light"))
                .font(.caption)
                .foregroundStyle(manager.strength == .light ? .primary : .secondary)
              Spacer()
              Text(preferences.localized("Medium"))
                .font(.caption)
                .foregroundStyle(manager.strength == .medium ? .primary : .secondary)
              Spacer()
              Text(preferences.localized("Strong"))
                .font(.caption)
                .foregroundStyle(manager.strength == .strong ? .primary : .secondary)
            }
            .accessibilityHidden(true)
          }
        }
      }
    }
    .formStyle(.grouped)
  }

  private func localizedStrengthName(_ strength: BlurStrength) -> String {
    switch strength {
    case .light: preferences.localized("Light")
    case .medium: preferences.localized("Medium")
    case .strong: preferences.localized("Strong")
    }
  }
}

/// Live visual preview of the selected blur style and Gaussian strength over a simulated subtitled video frame.
private struct StylePreviewCard: View {
  let style: BlurStyle
  let strength: BlurStrength
  let preferences: AppPreferences

  private let barCornerRadius: CGFloat = 12

  var body: some View {
    ZStack {
      sampleVideoScene
      blurOverlay
    }
    .frame(maxWidth: .infinity)
    .frame(height: 128)
    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
    )
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(accessibilityDescription)
  }

  private var sampleVideoScene: some View {
    ZStack {
      LinearGradient(
        colors: [Color(red: 0.12, green: 0.18, blue: 0.28), Color(red: 0.08, green: 0.11, blue: 0.16)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
      )
      HStack(spacing: 36) {
        Circle()
          .fill(Color(red: 0.92, green: 0.65, blue: 0.34).opacity(0.45))
          .frame(width: 68, height: 68)
          .offset(y: -14)
        RoundedRectangle(cornerRadius: 14)
          .fill(Color(red: 0.32, green: 0.68, blue: 0.88).opacity(0.32))
          .frame(width: 110, height: 56)
          .offset(y: 12)
      }
      VStack {
        Spacer()
        sampleSubtitle
          .padding(.horizontal, 24)
          .padding(.bottom, 19)
      }
    }
  }

  private var sampleSubtitle: some View {
    Text(preferences.localized("SubMist hides subtitles while you listen."))
      .font(.system(size: 15, weight: .bold))
      .foregroundStyle(.white)
      .shadow(color: .black, radius: 1, x: 0, y: 1)
      .shadow(color: .black.opacity(0.9), radius: 2, x: 0, y: 0)
      .lineLimit(1)
      .minimumScaleFactor(0.85)
  }

  @ViewBuilder
  private var blurOverlay: some View {
    let shape = RoundedRectangle(cornerRadius: barCornerRadius, style: .continuous)
    switch style {
    case .glass:
      if #available(macOS 26, *) {
        // Within the same window, `.glassEffect(.clear)` only adds light refraction and leaves text readable,
        // whereas a separate `NSGlassEffectView` panel blurs subtitles completely. Pre-blur the masked backdrop
        // to match the real panel's opacity/unintelligibility, then layer Liquid Glass chrome on top.
        ZStack {
          sampleVideoScene
            .compositingGroup()
            .blur(radius: 16, opaque: true)
            .mask(barPlacement { shape })
          barPlacement {
            Color.clear
              .glassEffect(.clear, in: .rect(cornerRadius: barCornerRadius))
          }
        }
      } else {
        gaussianOverlay(shape: shape)
      }
    case .gaussian:
      gaussianOverlay(shape: shape)
    case .solid:
      barPlacement {
        shape
          .fill(Color.black)
          .overlay(shape.strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
      }
    }
  }

  private func barPlacement<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    VStack {
      Spacer()
      content()
        .frame(maxWidth: 340)
        .frame(height: 40)
        .padding(.bottom, 10)
    }
    .padding(.horizontal, 16)
  }

  private func gaussianOverlay(shape: RoundedRectangle) -> some View {
    // Matches Core's strength progression so even Light renders subtitles unreadable in the preview bar.
    let previewRadius = strength.radius(areaHeight: 60) * 0.65
    return
      sampleVideoScene
      // Not `drawingGroup()`: it renders with Metal inside the app, which aborts on virtual GPUs such as the CI's.
      .compositingGroup()
      .blur(radius: previewRadius, opaque: true)
      .mask(barPlacement { shape })
      .overlay(barPlacement { shape.strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5) })
  }

  private var accessibilityDescription: String {
    switch style {
    case .glass:
      return preferences.localized("Preview of Liquid Glass blur style over sample subtitles")
    case .gaussian:
      let level: String =
        switch strength {
        case .light: preferences.localized("Light")
        case .medium: preferences.localized("Medium")
        case .strong: preferences.localized("Strong")
        }
      return preferences.localized("Preview of Gaussian Blur style (\(level) strength) over sample subtitles")
    case .solid:
      return preferences.localized("Preview of Solid Black blur style over sample subtitles")
    }
  }
}

// MARK: - Shortcuts Tab

private struct ShortcutsSettingsTab: View {
  @Bindable var manager: BlurManager
  let preferences: AppPreferences

  @State private var recordingAction: HotKeyAction?
  @State private var transientIssues: [HotKeyAction: HotKeyIssue] = [:]
  @State private var keyMonitor: Any?

  var body: some View {
    Form {
      Section(preferences.localized("Global Shortcuts")) {
        ForEach(HotKeyAction.allCases, id: \.self) { action in
          VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
              Text(
                HotKeys.actionName(
                  for: action, table: preferences.localizationTable, bundle: preferences.localizationBundle, locale: preferences.locale))
              Spacer()
              recorderButton(for: action)
              clearButton(for: action)
            }
            if let issue = transientIssues[action] ?? manager.hotKeyIssues[action] {
              Label(
                HotKeys.localizedMessage(
                  for: issue, table: preferences.localizationTable, bundle: preferences.localizationBundle, locale: preferences.locale),
                systemImage: "exclamationmark.triangle.fill"
              )
              .font(.caption)
              .foregroundStyle(.orange)
            }
          }
          .padding(.vertical, 2)
        }
      }

      Section {
        HStack(alignment: .center) {
          Text(preferences.localized("Include Command, Option, or Control. One-shot shortcuts may also use F1–F20."))
            .font(.caption)
            .foregroundStyle(.secondary)
          Spacer()
          Button(preferences.localized("Restore Defaults")) {
            stopRecording()
            transientIssues.removeAll()
            manager.resetHotKeys(notify: false)
          }
          .fixedSize()
          .disabled(manager.hotKeyBindings == .standard && manager.hotKeyIssues.isEmpty && transientIssues.isEmpty)
        }
      }
    }
    .formStyle(.grouped)
    .onDisappear { stopRecording() }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
      stopRecording()
    }
  }

  private func recorderButton(for action: HotKeyAction) -> some View {
    let isRecording = recordingAction == action
    let currentDisplay = manager.hotKey(for: action).map {
      HotKeys.displayString(
        for: $0, table: preferences.localizationTable, bundle: preferences.localizationBundle, locale: preferences.locale)
    }
    let labelText: String =
      if isRecording {
        preferences.localized("Press shortcut…")
      } else if let currentDisplay {
        currentDisplay
      } else {
        preferences.localized("Not Set")
      }
    let actionTitle = HotKeys.actionName(
      for: action, table: preferences.localizationTable, bundle: preferences.localizationBundle, locale: preferences.locale)

    return Button {
      if isRecording {
        stopRecording()
      } else {
        startRecording(for: action)
      }
    } label: {
      Text(labelText)
        .font(.system(.body, design: isRecording || currentDisplay == nil ? .default : .monospaced))
        .foregroundStyle(isRecording ? Color.accentColor : (currentDisplay == nil ? .secondary : .primary))
        .frame(minWidth: 112)
    }
    .buttonStyle(.bordered)
    .tint(isRecording ? .accentColor : nil)
    .accessibilityLabel(actionTitle)
    .accessibilityValue(labelText)
    .accessibilityHint(
      isRecording
        ? preferences.localized("Press a key combination, or press Escape to cancel.")
        : preferences.localized("Click to record a new global shortcut.")
    )
  }

  private func clearButton(for action: HotKeyAction) -> some View {
    let actionTitle = HotKeys.actionName(
      for: action, table: preferences.localizationTable, bundle: preferences.localizationBundle, locale: preferences.locale)
    return Button {
      if recordingAction == action { stopRecording() }
      transientIssues.removeValue(forKey: action)
      manager.setHotKey(nil, for: action, notify: false)
    } label: {
      Image(systemName: "xmark.circle.fill")
        .foregroundStyle(.secondary)
    }
    .buttonStyle(.plain)
    .disabled(manager.hotKey(for: action) == nil)
    .accessibilityLabel(preferences.localized("Clear shortcut for \(actionTitle)"))
  }

  private func startRecording(for action: HotKeyAction) {
    stopRecording()
    transientIssues.removeValue(forKey: action)
    recordingAction = action
    manager.setHotKeysSuspended(true)
    // Local event monitor only receives keystrokes directed at our own window and requires no system permissions.
    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
      guard !event.isARepeat else { return nil }
      let modifiers = HotKeyModifiers(appKitFlags: event.modifierFlags)
      if Int(event.keyCode) == kVK_Escape && modifiers.isEmpty {
        stopRecording()
        return nil
      }
      let candidate = HotKey(keyCode: UInt32(event.keyCode), modifiers: modifiers)
      stopRecording()
      if let issue = manager.setHotKey(candidate, for: action, notify: false) {
        transientIssues[action] = issue
      } else {
        transientIssues.removeValue(forKey: action)
      }
      return nil
    }
  }

  private func stopRecording() {
    if let monitor = keyMonitor {
      NSEvent.removeMonitor(monitor)
      keyMonitor = nil
    }
    if recordingAction != nil {
      recordingAction = nil
      manager.setHotKeysSuspended(false)
    }
  }
}

// MARK: - Apps Tab

private struct AppsSettingsTab: View {
  @Bindable var manager: BlurManager
  let preferences: AppPreferences
  let onDrawArea: () -> Void

  var body: some View {
    Form {
      if manager.profileFileError {
        Section {
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
              .foregroundStyle(.orange)
              .accessibilityHidden(true)
            Text(preferences.localized("App settings could not be saved. Changes are temporary."))
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
      }
      Section {
        Toggle(preferences.localized("Remember blur by website"), isOn: $manager.rememberWebsites)
        if manager.rememberWebsites {
          Text(
            preferences.localized(
              "Open Safari or a Chromium browser and allow access below. Draw a new area on each site. Only the domain is saved.")
          )
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          ForEach(manager.runningBrowsers, id: \.processIdentifier) { app in
            let name = app.localizedName ?? app.bundleIdentifier ?? ""
            LabeledContent(name) {
              if manager.permissions[app.processIdentifier] == true {
                Text(preferences.localized("Allowed"))
              } else {
                Button(preferences.localized("Allow Access…")) { manager.requestAccess(app) }
                  .accessibilityLabel(preferences.localized("Allow access to \(name)"))
              }
            }
          }
          Text(
            preferences.localized(
              "Without access, SubMist uses app settings. To restore access, go to System Settings → Privacy & Security → Automation.")
          )
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
      }
      if manager.blurs.isEmpty && manager.profiles.apps.isEmpty && manager.profiles.websites.isEmpty {
        Section(preferences.localized("No Apps Blurred Yet")) {
          Text(preferences.localized("Draw a blur area over a video player to see and manage it here."))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
          Button(preferences.localized("Draw Area to Blur…"), action: onDrawArea)
        }
      }
      ForEach(manager.profiles.websites.sorted { $0.id < $1.id }) { profile in
        SavedProfileSection(profile: profile, manager: manager, preferences: preferences)
      }
      if !manager.isEnabled {
        Section {
          HStack(spacing: 8) {
            Image(systemName: "eye.slash")
              .foregroundStyle(.secondary)
              .accessibilityHidden(true)
            Text(preferences.localized("All blurs are currently hidden."))
              .foregroundStyle(.secondary)
            Spacer()
            Button(preferences.localized("Show Blur")) {
              manager.isEnabled = true
            }
            .controlSize(.small)
          }
        }
      }
      ForEach(manager.profiles.apps) { profile in
        SavedProfileSection(profile: profile, manager: manager, preferences: preferences)
      }
      let temporary = manager.blurs.filter { $0.bundleIdentifier == nil }
      if !temporary.isEmpty {
        Section(preferences.localized("This Session Only")) {
          ForEach(temporary) { blur in
            AppBlurRow(blur: blur, manager: manager, preferences: preferences)
          }
        }
      }
    }
    .formStyle(.grouped)
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      manager.updateBrowserPermissions()
    }
    .task(id: manager.rememberWebsites) { manager.updateBrowserPermissions() }
  }
}

private struct SavedProfileSection: View {
  let profile: SavedAppProfile
  let manager: BlurManager
  let preferences: AppPreferences

  private var name: String {
    let app =
      NSWorkspace.shared.urlForApplication(withBundleIdentifier: profile.bundleIdentifier).map {
        FileManager.default.displayName(atPath: $0.path)
      } ?? profile.bundleIdentifier
    return profile.domain.map { "\($0.name) · \(app)" } ?? app
  }

  private func binding<Value>(_ key: WritableKeyPath<SavedAppProfile, Value>) -> Binding<Value> {
    Binding(
      get: { (manager.profiles[profile.id] ?? profile)[keyPath: key] },
      set: { value in manager.editProfile(profile.id) { $0[keyPath: key] = value } })
  }

  var body: some View {
    Section(name) {
      Toggle(preferences.localized("Show Blur"), isOn: binding(\.isEnabled))
        .accessibilityLabel(preferences.localized("Show blur for \(name)"))
      ResizePicker(selection: binding(\.resizeBehavior), preferences: preferences, allowsDefault: true)
      AppStylePickers(style: binding(\.style), strength: binding(\.strength), preferences: preferences)
      Button(role: .destructive) {
        manager.deleteProfile(profile.id)
      } label: {
        Label(preferences.localized("Remove"), systemImage: "trash")
      }
      .accessibilityLabel(preferences.localized("Remove \(name)"))
    }
  }
}

private struct ResizePicker: View {
  @Binding var selection: ResizeBehavior?
  let preferences: AppPreferences
  let allowsDefault: Bool

  var body: some View {
    Picker(preferences.localized("When the Player Resizes"), selection: $selection) {
      if allowsDefault {
        Text(preferences.localized("Use Global Default")).tag(ResizeBehavior?.none)
      }
      Text(preferences.localized("Scale Proportionally")).tag(ResizeBehavior?.some(.proportional))
      Text(preferences.localized("Keep Size and Bottom Margin")).tag(ResizeBehavior?.some(.keepSize))
      Text(preferences.localized("Detect Subtitles Again")).tag(ResizeBehavior?.some(.redetect))
    }
    if selection == .redetect {
      Text(preferences.localized("Automatic detection requires Screen Recording access. Without it, the blur scales proportionally."))
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

struct AppStylePickers: View {
  @Binding var style: BlurStyle
  @Binding var strength: BlurStrength
  let preferences: AppPreferences

  var body: some View {
    let effective = style.available(glass: BlurManager.isGlassAvailable, gaussian: PrivateGaussian.isAvailable)
    Picker(preferences.localized("Style"), selection: Binding(get: { effective }, set: { style = $0 })) {
      if #available(macOS 26, *) { Text(preferences.localized("Glass")).tag(BlurStyle.glass) }
      if PrivateGaussian.isAvailable { Text(preferences.localized("Gaussian Blur")).tag(BlurStyle.gaussian) }
      Text(preferences.localized("Solid Black")).tag(BlurStyle.solid)
    }
    if effective == .gaussian {
      Picker(preferences.localized("Strength"), selection: $strength) {
        Text(preferences.localized("Light")).tag(BlurStrength.light)
        Text(preferences.localized("Medium")).tag(BlurStrength.medium)
        Text(preferences.localized("Strong")).tag(BlurStrength.strong)
      }
    }
  }
}

extension SubtitleMaskLanguage {
  @MainActor
  func localizedTitle(preferences: AppPreferences) -> String {
    switch self {
    case .all: preferences.localized("All Languages")
    case .chinese: preferences.localized("Chinese Only")
    case .english: preferences.localized("English Only")
    case .japanese: preferences.localized("Japanese Only")
    }
  }
}

private struct HoverToolbarSettings: View {
  @Binding var selection: ToolbarPreferences
  let preferences: AppPreferences

  var body: some View {
    Picker(preferences.localized("Position"), selection: $selection.alignment) {
      Text(preferences.localized("Follow Pointer")).tag(ToolbarAlignment.followPointer)
      Text(preferences.localized("Center on Blur Bar")).tag(ToolbarAlignment.center)
    }
    Picker(preferences.localized("Hover Delay"), selection: $selection.hoverDelay) {
      Text(preferences.localized("Short (0.15 s)")).tag(ToolbarHoverDelay.short)
      Text(preferences.localized("Medium (0.25 s)")).tag(ToolbarHoverDelay.medium)
      Text(preferences.localized("Long (0.4 s)")).tag(ToolbarHoverDelay.long)
    }
    Picker(preferences.localized("Animation Speed"), selection: $selection.animationSpeed) {
      Text(preferences.localized("Snappy")).tag(ToolbarAnimationSpeed.snappy)
      Text(preferences.localized("Standard")).tag(ToolbarAnimationSpeed.standard)
      Text(preferences.localized("Gentle")).tag(ToolbarAnimationSpeed.gentle)
    }
  }
}

struct SubtitleMaskLanguagePicker: View {
  @Binding var selection: SubtitleMaskLanguage
  let preferences: AppPreferences

  var body: some View {
    Picker(preferences.localized("Language to Blur"), selection: $selection) {
      ForEach(SubtitleMaskLanguage.allCases, id: \.self) { option in
        Text(option.localizedTitle(preferences: preferences)).tag(option)
      }
    }
  }
}

private struct AppBlurRow: View {
  @Bindable var blur: AppBlur
  let manager: BlurManager
  let preferences: AppPreferences

  private var appIcon: NSImage? {
    NSRunningApplication(processIdentifier: pid_t(blur.owner))?.icon
  }

  private var statusText: String {
    if !manager.isEnabled {
      return preferences.localized("Paused (all blurs hidden)")
    }
    return preferences.localized(blur.isShown ? "Blur visible" : "Blur hidden")
  }

  var body: some View {
    HStack(spacing: 10) {
      if let icon = appIcon {
        Image(nsImage: icon)
          .resizable()
          .frame(width: 24, height: 24)
          .accessibilityHidden(true)
      } else {
        Image(systemName: "app")
          .font(.title3)
          .frame(width: 24, height: 24)
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
      }

      VStack(alignment: .leading, spacing: 2) {
        Text(blur.appName)
        Text(statusText)
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      Spacer()

      Toggle(
        isOn: Binding(
          get: { blur.isShown },
          set: { manager.setShown($0, for: blur) }
        )
      ) {
        Text(preferences.localized("Show"))
      }
      .toggleStyle(.switch)
      .labelsHidden()
      .disabled(!manager.isEnabled)
      .accessibilityLabel(preferences.localized("Show blur for \(blur.appName)"))

      Button(role: .destructive) {
        manager.remove(blur)
      } label: {
        Image(systemName: "trash")
      }
      .buttonStyle(.borderless)
      .accessibilityLabel(preferences.localized("Remove \(blur.appName)"))
    }
    .padding(.vertical, 2)
  }
}

// MARK: - First-Launch Guide

/// Three-step native onboarding guide shown on first launch.
struct OnboardingView: View {
  let manager: BlurManager
  let preferences: AppPreferences
  let onFinish: (_ startDrawing: Bool) -> Void

  @State private var step: OnboardingStep = .welcome

  var body: some View {
    VStack(spacing: 0) {
      VStack(spacing: 16) {
        Image(systemName: stepIcon)
          .font(.system(size: 44))
          .foregroundStyle(Color.accentColor)
          .frame(height: 52)
          .accessibilityHidden(true)

        Text(stepTitle)
          .font(.title2.weight(.semibold))
          .multilineTextAlignment(.center)

        stepBody
          .frame(maxWidth: 380)
      }
      .padding(.horizontal, 28)
      .padding(.top, 28)
      .padding(.bottom, 20)
      .frame(maxWidth: .infinity, maxHeight: .infinity)

      Divider()

      HStack {
        if step.isFirst {
          Button(preferences.localized("Skip")) {
            onFinish(false)
          }
        } else {
          Button(preferences.localized("Back")) {
            if let previous = step.previous { step = previous }
          }
        }

        Spacer()

        stepIndicator

        Spacer()

        if step.isLast {
          Button(preferences.localized("Done")) {
            onFinish(false)
          }
          Button(preferences.localized("Draw Area Now")) {
            onFinish(true)
          }
          .buttonStyle(.borderedProminent)
          .keyboardShortcut(.defaultAction)
        } else {
          Button(preferences.localized("Next")) {
            if let next = step.next { step = next }
          }
          .buttonStyle(.borderedProminent)
          .keyboardShortcut(.defaultAction)
        }
      }
      .padding(.horizontal, 20)
      .padding(.vertical, 14)
    }
    .frame(width: 480, height: 370)
    .environment(\.locale, preferences.locale)
  }

  private var stepIcon: String {
    switch step {
    case .welcome: "captions.bubble"
    case .drawArea: "rectangle.dashed"
    case .controls: "eye"
    }
  }

  private var stepTitle: String {
    switch step {
    case .welcome: preferences.localized("Hide Hardcoded Subtitles")
    case .drawArea: preferences.localized("Draw Over the Subtitles")
    case .controls: preferences.localized("Peek and Control Anytime")
    }
  }

  @ViewBuilder
  private var stepBody: some View {
    switch step {
    case .welcome:
      VStack(spacing: 14) {
        Text(
          preferences.localized(
            "SubMist covers subtitles in your video player so you can practice listening, and stays out of the way when you switch apps.")
        )
        .multilineTextAlignment(.center)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        HStack(alignment: .top, spacing: 10) {
          Image(systemName: "checkmark.shield")
            .foregroundStyle(Color.accentColor)
            .accessibilityHidden(true)
          Text(
            preferences.localized(
              "No permissions required — manual drawing and blurring work without screen recording or accessibility access.")
          )
          .font(.callout)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
      }
    case .drawArea:
      VStack(alignment: .leading, spacing: 10) {
        onboardingBullet(number: "1", text: preferences.localized("Open your video player and start playing a video."))
        onboardingBullet(number: "2", text: drawInstructionText)
        onboardingBullet(
          number: "3", text: preferences.localized("Drag a rectangle over the subtitles. Press Esc anytime to cancel."))
      }
    case .controls:
      VStack(alignment: .leading, spacing: 12) {
        onboardingIconRow(
          systemImage: "cursorarrow.click",
          text: preferences.localized("Clicks pass straight through the blur to your video.")
        )
        onboardingIconRow(systemImage: "eye", text: peekInstructionText)
        onboardingIconRow(systemImage: "eye.slash", text: toggleInstructionText)
      }
    }
  }

  private var drawInstructionText: String {
    if let key = shortcutDisplay(.drawArea) {
      return preferences.localized("Click SubMist in the menu bar and choose “Draw Area to Blur…” (or press \(key)).")
    }
    return preferences.localized("Click SubMist in the menu bar and choose “Draw Area to Blur…”.")
  }

  private var peekInstructionText: String {
    if let key = shortcutDisplay(.peek) {
      return preferences.localized("Hold \(key) whenever you want to peek at the subtitles.")
    }
    return preferences.localized("Set a Hold to Peek shortcut in Settings whenever you want a quick look.")
  }

  private var toggleInstructionText: String {
    if let key = shortcutDisplay(.toggleBlur) {
      return preferences.localized("Press \(key) to hide or show the blur, or adjust styles in Settings.")
    }
    return preferences.localized("Hide or show the blur from the menu bar, or customize styles in Settings.")
  }

  private func shortcutDisplay(_ action: HotKeyAction) -> String? {
    manager.hotKey(for: action).map {
      HotKeys.displayString(
        for: $0, table: preferences.localizationTable, bundle: preferences.localizationBundle, locale: preferences.locale)
    }
  }

  private func onboardingIconRow(systemImage: String, text: String) -> some View {
    HStack(alignment: .top, spacing: 10) {
      Image(systemName: systemImage)
        .foregroundStyle(Color.accentColor)
        .frame(width: 20, alignment: .center)
        .accessibilityHidden(true)
      Text(text)
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func onboardingBullet(number: String, text: String) -> some View {
    HStack(alignment: .top, spacing: 10) {
      Text(number)
        .font(.caption.weight(.semibold))
        .foregroundStyle(.white)
        .frame(width: 20, height: 20)
        .background(Color.accentColor, in: Circle())
        .accessibilityHidden(true)
      Text(text)
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private var stepIndicator: some View {
    HStack(spacing: 6) {
      ForEach(OnboardingStep.allCases, id: \.self) { item in
        Circle()
          .fill(item == step ? Color.accentColor : Color.secondary.opacity(0.3))
          .frame(width: 7, height: 7)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(preferences.localized("Step \(step.displayNumber) of \(OnboardingStep.count)"))
  }
}
