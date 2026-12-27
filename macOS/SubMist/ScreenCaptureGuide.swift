import AppKit
import SubMistCore
import SwiftUI

/// Explains screen recording before macOS asks for it, and afterwards says how to turn it on. Drawing by hand is
/// offered on every page.
struct ScreenCaptureGuide: View {
  let permission: ScreenCapturePermission
  let preferences: AppPreferences

  var body: some View {
    VStack(spacing: 0) {
      if let page = permission.flow.page {
        VStack(spacing: 16) {
          Image(systemName: page == .explanation ? "text.viewfinder" : "gearshape")
            .font(.system(size: 40))
            .foregroundStyle(Color.accentColor)
            .frame(height: 48)
            .accessibilityHidden(true)

          Text(title(page))
            .font(.title2.weight(.semibold))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)

          VStack(alignment: .leading, spacing: 12) {
            if page == .explanation {
              row("camera.viewfinder", whyText)
            } else {
              row("1.circle", turnOnText)
              row("2.circle", reopenText)
            }
            row("lock.shield", privacyText)
            row("rectangle.dashed", manualText)
          }
          .padding(14)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .padding(.horizontal, 24)
        .padding(.top, 24)
        .padding(.bottom, 20)

        Divider()

        HStack {
          Button(preferences.localized("Not Now")) { permission.send(.dismissed) }
            .keyboardShortcut(.cancelAction)
          Spacer()
          Button(preferences.localized("Draw Area Instead")) { permission.send(.drawManuallyChosen) }
          Button(preferences.localized(page == .explanation ? "Continue" : "Open System Settings")) {
            permission.send(page == .explanation ? .continueChosen : .openSettingsChosen)
          }
          .buttonStyle(.borderedProminent)
          .keyboardShortcut(.defaultAction)
        }
        .controlSize(.large)
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
      }
    }
    .frame(width: 460)
    .environment(\.locale, preferences.locale)
    .onChange(of: permission.flow.page) { _, page in
      // VoiceOver would otherwise stay silent while the text under it changes.
      if let page { AccessibilityNotification.Announcement(title(page)).post() }
    }
  }

  private func row(_ systemImage: String, _ text: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Image(systemName: systemImage)
        .foregroundStyle(Color.accentColor)
        .frame(width: 20)
        .accessibilityHidden(true)
      Text(text)
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }
    .accessibilityElement(children: .combine)
  }

  private func title(_ page: ScreenCapturePermissionFlow.Page) -> String {
    switch page {
    case .explanation: preferences.localized("Subtitle detection needs screen recording")
    case .denied: preferences.localized("Screen recording is turned off")
    case .needsRestart: preferences.localized("Turn on SubMist in System Settings")
    }
  }

  private var whyText: String {
    preferences.localized(
      "Only when you ask SubMist to find subtitles, it takes a few still pictures of the current player to see where they are.")
  }

  private var privacyText: String {
    preferences.localized("Pictures are processed only on this Mac. They are never saved or uploaded, and no audio is recorded.")
  }

  private var manualText: String {
    preferences.localized("If you decline or decide later, you can still draw the blur area yourself. That needs no permission.")
  }

  private var turnOnText: String {
    // The name of the list as System Settings shows it.
    let list =
      if #available(macOS 15, *) {
        preferences.localized("Screen & System Audio Recording")
      } else {
        preferences.localized("Screen Recording")
      }
    return preferences.localized("Open System Settings → Privacy & Security → \(list), and turn on SubMist.")
  }

  private var reopenText: String {
    preferences.localized("Then quit SubMist and open it again. If macOS offers “Quit & Reopen”, choose that.")
  }
}
