import SubMistCore
import SwiftUI

@main
struct SubMistApp: App {
  @State private var manager = BlurManager(onHotKeyIssues: HotKeys.presentIssues)

  var body: some Scene {
    MenuBarExtra("SubMist", systemImage: "captions.bubble") {
      BlurMenu(manager: manager)
    }
  }
}

private struct BlurMenu: View {
  @Bindable var manager: BlurManager

  var body: some View {
    Button("Draw Area to Blur…") { manager.drawArea() }
    if !manager.hotKeyIssues.isEmpty {
      Button("Global Shortcut Conflict…") {
        let ordered = HotKeyAction.allCases.compactMap { manager.hotKeyIssues[$0] }
        HotKeys.presentIssues(ordered)
      }
    }
    if !manager.blurs.isEmpty {
      Toggle("Show Blur", isOn: $manager.isEnabled)
      Divider()
      ForEach(manager.blurs) { blur in
        Menu(blur.appName) { AppBlurMenu(blur: blur, manager: manager) }
      }
    }
    Divider()
    Picker("Style", selection: $manager.style) {
      if #available(macOS 26, *) { Text("Glass").tag(BlurStyle.glass) }
      if PrivateGaussian.isAvailable { Text("Gaussian Blur").tag(BlurStyle.gaussian) }
      Text("Solid Black").tag(BlurStyle.solid)
    }
    if manager.style == .gaussian {
      Picker("Strength", selection: $manager.strength) {
        Text("Light").tag(BlurStrength.light)
        Text("Medium").tag(BlurStrength.medium)
        Text("Strong").tag(BlurStrength.strong)
      }
    }
    Divider()
    Text("SubMist \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
    Button("Quit SubMist") { NSApplication.shared.terminate(nil) }
      .keyboardShortcut("q")
  }
}

private struct AppBlurMenu: View {
  @Bindable var blur: AppBlur
  let manager: BlurManager

  var body: some View {
    Toggle("Show", isOn: $blur.isShown)
    Toggle("Adjust Position", isOn: $blur.isAdjusting)
    Button("Remove") { manager.remove(blur) }
  }
}
