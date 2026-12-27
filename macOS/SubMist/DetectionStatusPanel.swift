import AppKit
import Observation
import SubMistCore
import SwiftUI

/// Floating non-activating status pill for OCR subtitle detection (`scanning`, `found`, and `notFound`).
/// Positioned using the same layout rules as the hover toolbar and never steals keyboard focus.
@MainActor
final class DetectionStatusPanel {
  enum State: Equatable {
    case scanning
    case found
    case notFound
    case languageNotFound(SubtitleMaskLanguage)
  }

  private static let horizontalBleed = 14.0
  private static let verticalBleed = 20.0
  static let foundDismissDelay = 1.3
  static let notFoundDismissDelay = 6.0

  let panel: NonActivatingPanel
  private let model: DetectionStatusViewModel
  private let preferences: AppPreferences
  private var host: FirstMouseHostingView<DetectionStatusView>!
  private var dismissWorkItem: DispatchWorkItem?
  private var hideOrderOutWorkItem: DispatchWorkItem?
  private var lastBar: Rect?
  private var lastScreen: Rect?
  private var lastPlayerBounds: Rect?

  private(set) var placement: ToolbarLayout?

  var isVisible: Bool { model.isPresented }
  var currentState: State? { model.isPresented ? model.state : nil }
  var visibleFrame: Rect? { model.isPresented ? placement?.frame : nil }
  var ownWindowIDs: Set<Int> {
    let id = panel.windowNumber
    return id == -1 ? [] : [id]
  }

  init(
    preferences: AppPreferences,
    onRetry: @escaping () -> Void,
    onDrawManually: @escaping () -> Void,
    onBlurAllLanguages: @escaping () -> Void = {}
  ) {
    self.preferences = preferences
    self.model = DetectionStatusViewModel(preferences: preferences)
    panel = NonActivatingPanel(levelOffset: 2)

    model.onRetry = onRetry
    model.onDrawManually = onDrawManually
    model.onBlurAllLanguages = onBlurAllLanguages
    model.onContentSize = { [weak self] size in
      self?.handleContentSize(size)
    }

    host = FirstMouseHostingView(rootView: DetectionStatusView(model: model))
    host.sizingOptions = []
    panel.contentView = host
  }

  func show(
    state: State,
    bar: Rect,
    screen: Rect,
    playerBounds: Rect?,
    autoDismissAfter: TimeInterval? = nil
  ) {
    dismissWorkItem?.cancel()
    dismissWorkItem = nil
    hideOrderOutWorkItem?.cancel()
    hideOrderOutWorkItem = nil
    model.refreshAccessibility()

    let stateChanged = model.state != state || !model.isPresented
    model.state = state
    if stateChanged {
      host.rootView = DetectionStatusView(model: model)
    }

    lastBar = bar
    lastScreen = screen
    lastPlayerBounds = playerBounds

    let measured = measuredSize()
    applyLayout(bar: bar, size: measured, screen: screen, playerBounds: playerBounds)
    if !panel.isVisible {
      panel.orderFrontRegardless()
    }
    if !model.isPresented {
      model.isPresented = true
    }

    if stateChanged {
      announceState(state)
    }

    if let delay = autoDismissAfter {
      let work = DispatchWorkItem { [weak self] in
        self?.hide()
      }
      dismissWorkItem = work
      DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
  }

  func reposition(bar: Rect, screen: Rect, playerBounds: Rect?) {
    guard model.isPresented else { return }
    lastBar = bar
    lastScreen = screen
    lastPlayerBounds = playerBounds
    let size = (placement?.frame.width).map { Size(width: $0, height: ToolbarLayout.toolbarHeight) } ?? measuredSize()
    applyLayout(bar: bar, size: size, screen: screen, playerBounds: playerBounds)
  }

  func hide(immediate: Bool = false) {
    dismissWorkItem?.cancel()
    dismissWorkItem = nil
    hideOrderOutWorkItem?.cancel()
    hideOrderOutWorkItem = nil
    guard model.isPresented || panel.isVisible else { return }
    model.isPresented = false

    let reducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    if immediate || reducedMotion {
      panel.orderOut(nil)
      model.state = nil
      placement = nil
      return
    }
    let work = DispatchWorkItem { [weak self] in
      guard let self, !self.model.isPresented else { return }
      self.panel.orderOut(nil)
      self.model.state = nil
      self.placement = nil
    }
    hideOrderOutWorkItem = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
  }

  private func measuredSize() -> Size {
    host.layoutSubtreeIfNeeded()
    let fit = host.fittingSize
    let width = max(120, Double(fit.width) - Self.horizontalBleed * 2)
    return Size(width: width.rounded(.up), height: ToolbarLayout.toolbarHeight)
  }

  private func applyLayout(bar: Rect, size: Size, screen: Rect, playerBounds: Rect?) {
    let computed = ToolbarLayout.compute(
      bar: bar, toolbarSize: size, screen: screen, playerBounds: playerBounds, anchorX: nil)
    placement = computed
    model.side = computed.side

    let windowFrame = computed.frame.appKit.insetBy(dx: -Self.horizontalBleed, dy: -Self.verticalBleed)
    if panel.frame != windowFrame {
      panel.setFrame(windowFrame, display: true)
    }
  }

  private func handleContentSize(_ size: CGSize) {
    let width = Double(size.width).rounded(.up)
    guard width >= 100 else { return }
    guard model.isPresented, let bar = lastBar, let screen = lastScreen else { return }
    let needsUpdate = placement.map { abs($0.frame.width - width) >= 1 } ?? true
    let panelDrift = abs(Double(panel.frame.width) - (width + Self.horizontalBleed * 2)) >= 1
    guard needsUpdate || panelDrift else { return }
    applyLayout(
      bar: bar, size: Size(width: width, height: ToolbarLayout.toolbarHeight), screen: screen, playerBounds: lastPlayerBounds)
  }

  private func announceState(_ state: State) {
    let message: String =
      switch state {
      case .scanning: preferences.localized("Finding subtitles…")
      case .found: preferences.localized("Aligned to subtitles")
      case .notFound: preferences.localized("No subtitles found. Try again when someone speaks.")
      case .languageNotFound(let target): Self.languageNotFoundMessage(for: target, preferences: preferences)
      }
    AccessibilityNotification.Announcement(message).post()
  }

  fileprivate static func languageNotFoundMessage(for target: SubtitleMaskLanguage, preferences: AppPreferences) -> String {
    switch target {
    case .chinese: preferences.localized("No Chinese subtitles found.")
    case .english: preferences.localized("No English subtitles found.")
    case .japanese: preferences.localized("No Japanese subtitles found.")
    case .all: preferences.localized("No subtitles found. Try again when someone speaks.")
    }
  }
}

@MainActor
@Observable
private final class DetectionStatusViewModel {
  let preferences: AppPreferences
  var state: DetectionStatusPanel.State? = nil
  var side: ToolbarSide = .above
  var isPresented = false
  var reduceMotion = false
  var reduceTransparency = false

  @ObservationIgnored var onRetry: () -> Void = {}
  @ObservationIgnored var onDrawManually: () -> Void = {}
  @ObservationIgnored var onBlurAllLanguages: () -> Void = {}
  @ObservationIgnored var onContentSize: (CGSize) -> Void = { _ in }

  init(preferences: AppPreferences) {
    self.preferences = preferences
    refreshAccessibility()
  }

  func refreshAccessibility() {
    reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
  }

  var usesAdaptiveGlass: Bool {
    if reduceTransparency { return false }
    if #available(macOS 26, *) { return true }
    return false
  }
}

private struct DetectionStatusView: View {
  @Bindable var model: DetectionStatusViewModel

  private var slideOffsetY: Double {
    guard !model.isPresented && !model.reduceMotion else { return 0 }
    switch model.side {
    case .above: return 16
    case .below: return -16
    case .inside: return 0
    }
  }

  private var transitionAnimation: Animation? {
    guard !model.reduceMotion else { return nil }
    return model.isPresented ? .spring(duration: 0.36, bounce: 0.16) : .smooth(duration: 0.24)
  }

  var body: some View {
    Group {
      if #available(macOS 26, *), model.usesAdaptiveGlass {
        GlassEffectContainer(spacing: 8) {
          pillRow
        }
      } else {
        pillRow
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 20)
    .allowsHitTesting(model.isPresented)
    .fixedSize()
    .environment(\.locale, model.preferences.locale)
  }

  @ViewBuilder
  private var pillRow: some View {
    HStack(spacing: 8) {
      switch model.state {
      case .scanning:
        statusCapsule {
          HStack(spacing: 8) {
            ScanningSpinner(isAnimating: model.isPresented && !model.reduceMotion, reduceMotion: model.reduceMotion)
            Text(model.preferences.localized("Finding subtitles…"))
              .font(.system(size: 13, weight: .regular))
              .fixedSize()
          }
          .padding(.horizontal, 16)
        }
      case .found:
        statusCapsule {
          HStack(spacing: 7) {
            Image(systemName: "checkmark")
              .font(.system(size: 14, weight: .semibold))
            Text(model.preferences.localized("Aligned to subtitles"))
              .font(.system(size: 13, weight: .regular))
              .fixedSize()
          }
          .padding(.horizontal, 16)
        }
      case .notFound:
        statusCapsule {
          Text(model.preferences.localized("No subtitles found. Try again when someone speaks."))
            .font(.system(size: 13, weight: .regular))
            .fixedSize()
            .padding(.horizontal, 16)
        }
        statusCapsule {
          HStack(spacing: 4) {
            StatusActionButton(
              title: model.preferences.localized("Try Again"),
              usesAdaptiveGlass: model.usesAdaptiveGlass,
              reduceMotion: model.reduceMotion,
              action: { model.onRetry() }
            )
            StatusActionButton(
              title: model.preferences.localized("Draw Manually"),
              usesAdaptiveGlass: model.usesAdaptiveGlass,
              reduceMotion: model.reduceMotion,
              action: { model.onDrawManually() }
            )
          }
          .padding(4)
        }
      case .languageNotFound(let target):
        statusCapsule {
          Text(DetectionStatusPanel.languageNotFoundMessage(for: target, preferences: model.preferences))
            .font(.system(size: 13, weight: .regular))
            .fixedSize()
            .padding(.horizontal, 16)
        }
        statusCapsule {
          HStack(spacing: 4) {
            StatusActionButton(
              title: model.preferences.localized("Blur All"),
              usesAdaptiveGlass: model.usesAdaptiveGlass,
              reduceMotion: model.reduceMotion,
              action: { model.onBlurAllLanguages() }
            )
            StatusActionButton(
              title: model.preferences.localized("Try Again"),
              usesAdaptiveGlass: model.usesAdaptiveGlass,
              reduceMotion: model.reduceMotion,
              action: { model.onRetry() }
            )
            StatusActionButton(
              title: model.preferences.localized("Draw Manually"),
              usesAdaptiveGlass: model.usesAdaptiveGlass,
              reduceMotion: model.reduceMotion,
              action: { model.onDrawManually() }
            )
          }
          .padding(4)
        }
      case nil:
        EmptyView()
      }
    }
    .background(StatusSizeReader { model.onContentSize($0) })
    .scaleEffect(model.isPresented || model.reduceMotion ? 1.0 : 0.94)
    .offset(y: slideOffsetY)
    .opacity(model.isPresented ? 1.0 : 0.0)
    .animation(transitionAnimation, value: model.isPresented)
  }

  @ViewBuilder
  private func statusCapsule<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
    if model.reduceTransparency {
      content()
        .frame(height: 44)
        .foregroundStyle(.white)
        .background(shape.fill(Color(white: 0.14)))
        .overlay(shape.stroke(Color.white.opacity(0.26), lineWidth: 0.75))
        .shadow(color: .black.opacity(0.38), radius: 8, y: 3)
    } else if #available(macOS 26, *) {
      content()
        .frame(height: 44)
        .foregroundStyle(.primary)
        .glassEffect(.regular, in: shape)
    } else {
      content()
        .frame(height: 44)
        .foregroundStyle(.white)
        .background(shape.fill(Color(white: 0.15, opacity: 0.84)))
        .overlay(shape.stroke(Color.white.opacity(0.24), lineWidth: 0.5))
        .overlay(shape.inset(by: -0.5).stroke(Color.black.opacity(0.45), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.34), radius: 10, y: 4)
    }
  }
}

private struct ScanningSpinner: View {
  let isAnimating: Bool
  let reduceMotion: Bool
  @State private var spinning = false

  var body: some View {
    if reduceMotion {
      Image(systemName: "text.viewfinder")
        .font(.system(size: 14, weight: .regular))
        .accessibilityHidden(true)
    } else {
      ZStack {
        Circle()
          .stroke(Color.primary.opacity(0.22), lineWidth: 1.6)
        Circle()
          .trim(from: 0, to: 0.72)
          .stroke(style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
          .rotationEffect(.degrees(spinning ? 360 : 0))
          .animation(spinning ? .linear(duration: 0.9).repeatForever(autoreverses: false) : nil, value: spinning)
      }
      .frame(width: 14, height: 14)
      .onAppear { spinning = isAnimating }
      .onChange(of: isAnimating) { _, next in spinning = next }
      .onDisappear { spinning = false }
      .accessibilityHidden(true)
    }
  }
}

private struct StatusActionButton: View {
  let title: String
  let usesAdaptiveGlass: Bool
  let reduceMotion: Bool
  let action: () -> Void

  @State private var isHovering = false

  private var hoverFill: Color {
    usesAdaptiveGlass ? Color.primary.opacity(0.10) : Color.white.opacity(0.16)
  }

  var body: some View {
    Button(action: action) {
      Text(title)
        .font(.system(size: 13, weight: .medium))
        .fixedSize()
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(Capsule().fill(isHovering ? hoverFill : .clear))
        .contentShape(Capsule())
    }
    .buttonStyle(StatusButtonScaleStyle(reduceMotion: reduceMotion))
    .onHover { isHovering = $0 }
    .accessibilityLabel(Text(title))
  }
}

private struct StatusButtonScaleStyle: ButtonStyle {
  let reduceMotion: Bool

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .scaleEffect(!reduceMotion && configuration.isPressed ? 0.95 : 1.0)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
  }
}

private struct StatusSizeReader: View {
  let onUpdate: (CGSize) -> Void

  var body: some View {
    GeometryReader { proxy in
      Color.clear
        .onAppear { onUpdate(proxy.size) }
        .onChange(of: proxy.size) { _, next in onUpdate(next) }
    }
  }
}
