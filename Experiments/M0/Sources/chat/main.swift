// chat: a stand-in for a chat app. Reads "front" on stdin and activates itself. Covers part of the player.
import AppKit
import Shared
let app = NSApplication.shared; app.setActivationPolicy(.regular)
let a = CommandLine.arguments.dropFirst().compactMap { Double($0) }
let w = NSWindow(contentRect: NSRect(x: a[0], y: a[1], width: 360, height: 420), styleMask: [.titled], backing: .buffered, defer: false)
w.title = "Chat stand-in"; w.backgroundColor = .systemGreen
DispatchQueue.global().async { while let l = readLine() { DispatchQueue.main.async { if l == "front" { app.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil) } } }; exit(0) }
app.run()
