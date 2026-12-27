import SwiftUI

@main
struct SubMistApp: App {
  var body: some Scene {
    MenuBarExtra("SubMist", systemImage: "captions.bubble") {
      Text("SubMist \(version)")
      Divider()
      Button("Quit SubMist") { NSApplication.shared.terminate(nil) }
        .keyboardShortcut("q")
    }
  }

  private var version: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
  }
}
