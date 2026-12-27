// swift-tools-version: 6.0
import PackageDescription

// Shared by every platform. Do not add platform frameworks here: CI builds this on macOS, Linux and Windows.
let package = Package(
  name: "SubMistCore",
  platforms: [.macOS(.v14)],
  products: [.library(name: "SubMistCore", targets: ["SubMistCore"])],
  targets: [
    .target(name: "SubMistCore"),
    .testTarget(name: "SubMistCoreTests", dependencies: ["SubMistCore"]),
  ]
)
