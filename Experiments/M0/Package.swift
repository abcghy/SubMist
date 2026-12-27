// swift-tools-version:5.9
import PackageDescription
let tools = ["render", "ocreval", "fullscreen", "follow", "power", "chat", "grid"]
let package = Package(
  name: "M0", platforms: [.macOS(.v14)],
  targets: [.target(name: "Shared")] + tools.map { .executableTarget(name: $0, dependencies: ["Shared"]) }
)
