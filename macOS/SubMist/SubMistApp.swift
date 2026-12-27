import AppKit
import Observation
import SubMistCore
import SwiftUI

@MainActor
@Observable
final class AppModel {
  let preferences: AppPreferences
  let manager: BlurManager
  let windows: AppWindows
  @ObservationIgnored private var launchObserver: NSObjectProtocol?

  init() {
    let preferences = AppPreferences()
    self.preferences = preferences
    let manager = BlurManager(
      screenCapture: ScreenCapturePermission(preferences: preferences),
      onHotKeyIssues: { issues in
        // Avoid blocking the first-launch guide with a modal alert; conflicts remain visible in the menu and Settings.
        guard preferences.hasCompletedOnboarding else { return }
        HotKeys.presentIssues(
          issues, table: preferences.localizationTable, bundle: preferences.localizationBundle, locale: preferences.locale)
      })
    self.manager = manager
    let windows = AppWindows(manager: manager, preferences: preferences)
    self.windows = windows

    launchObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didFinishLaunchingNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, !self.preferences.hasCompletedOnboarding else { return }
        self.windows.openOnboarding()
      }
    }
  }
}

@main
struct SubMistApp: App {
  @State private var app = AppModel()

  var body: some Scene {
    MenuBarExtra("SubMist", systemImage: "captions.bubble") {
      BlurMenu(manager: app.manager, preferences: app.preferences, windows: app.windows)
        .environment(\.locale, app.preferences.locale)
    }
  }
}

private struct BlurMenu: View {
  @Bindable var manager: BlurManager
  let preferences: AppPreferences
  let windows: AppWindows

  private var styleBinding: Binding<BlurStyle> {
    Binding(
      get: { manager.effectiveStyle },
      set: { manager.style = $0 }
    )
  }

  private var showBlurBinding: Binding<Bool> {
    Binding(
      get: { !manager.blurs.isEmpty && manager.isEnabled },
      set: { manager.isEnabled = $0 }
    )
  }

  var body: some View {
    Button(preferences.localized("Draw Area to Blur…")) { manager.drawArea() }
    Toggle(preferences.localized("Show Blur"), isOn: showBlurBinding)
      .disabled(manager.blurs.isEmpty)
    if !manager.hotKeyIssues.isEmpty {
      Button(preferences.localized("Global Shortcut Conflict…")) {
        windows.openSettings(tab: .shortcuts)
      }
    }
    if !manager.blurs.isEmpty {
      Divider()
      ForEach(manager.blurs) { blur in
        Menu(blur.appName) { AppBlurMenu(blur: blur, manager: manager, preferences: preferences) }
      }
    }
    Divider()
    Picker(preferences.localized("Style"), selection: styleBinding) {
      if #available(macOS 26, *) { Text(preferences.localized("Glass")).tag(BlurStyle.glass) }
      if PrivateGaussian.isAvailable { Text(preferences.localized("Gaussian Blur")).tag(BlurStyle.gaussian) }
      Text(preferences.localized("Solid Black")).tag(BlurStyle.solid)
    }
    if manager.effectiveStyle == .gaussian {
      Picker(preferences.localized("Strength"), selection: $manager.strength) {
        Text(preferences.localized("Light")).tag(BlurStrength.light)
        Text(preferences.localized("Medium")).tag(BlurStrength.medium)
        Text(preferences.localized("Strong")).tag(BlurStrength.strong)
      }
    }
    Divider()
    Button(preferences.localized("Settings…")) {
      windows.openSettings()
    }
    .keyboardShortcut(",")
    Divider()
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    Text(preferences.localized("SubMist \(version)"))
    Button(preferences.localized("Quit SubMist")) { NSApplication.shared.terminate(nil) }
      .keyboardShortcut("q")
  }
}

private struct AppBlurMenu: View {
  @Bindable var blur: AppBlur
  let manager: BlurManager
  let preferences: AppPreferences

  var body: some View {
    Toggle(
      preferences.localized("Show"),
      isOn: Binding(
        get: { blur.isShown },
        set: { manager.setShown($0, for: blur) }
      )
    )
    Toggle(
      preferences.localized("Adjust Position"),
      isOn: Binding(
        get: { blur.isAdjusting },
        set: { manager.setAdjusting($0, for: blur) }
      )
    )
    Divider()
    Button(preferences.localized("Remove")) { manager.remove(blur) }
  }
}
