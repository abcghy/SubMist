// A stand-in for a video player or chat app, driven by lines on stdin. Usage: player <x> <y> <width> <height> <title>
import AppKit

@MainActor final class Player {
  let title = CommandLine.arguments[5]
  var window = NSWindow()
  var sibling: NSWindow?

  func open() {
    let n = CommandLine.arguments[1...4].map { Double($0)! }
    window = NSWindow(
      contentRect: NSRect(x: n[0], y: n[1], width: n[2], height: n[3]), styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.title = title
    window.collectionBehavior = .fullScreenPrimary
    window.backgroundColor = title == "chat" ? .systemGreen : .darkGray
    window.orderFrontRegardless()
  }

  func obey(_ command: String) {
    switch command {
    case "front":
      NSApp.activate(ignoringOtherApps: true)
      window.makeKeyAndOrderFront(nil)
    case "sibling":
      sibling =
        sibling
        ?? NSWindow(
          contentRect: NSRect(x: 810, y: 120, width: 330, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
      sibling?.makeKeyAndOrderFront(nil)
    case "grow", "shrink":
      var frame = window.frame
      frame.size.width += command == "grow" ? 60 : -60
      window.setFrame(frame, display: true)
    case "move": window.setFrameOrigin(NSPoint(x: window.frame.minX - 70, y: window.frame.minY + 40))
    case "second":
      let place = NSScreen.screens.last!.frame
      window.setFrameOrigin(NSPoint(x: place.minX + 300, y: place.minY + 200))
    case "main": window.setFrameOrigin(NSPoint(x: 200, y: 200))
    case "minimise": window.miniaturize(nil)
    case "restore": window.deminiaturize(nil)
    case "toolbar":
      window.toolbar = NSToolbar(identifier: "Browser")
    case "fullscreen":
      obey("front")
      window.toggleFullScreen(nil)
    case "close": window.close()
    case "open": open()
    default: break
    }
  }
}

MainActor.assumeIsolated {
  let app = NSApplication.shared
  app.setActivationPolicy(.regular)
  let player = Player()
  player.open()
  DispatchQueue.global().async {
    while let line = readLine() { DispatchQueue.main.async { player.obey(line) } }
    exit(0)
  }
  app.run()
}
