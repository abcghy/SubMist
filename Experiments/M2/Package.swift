// swift-tools-version:5.9
import PackageDescription
let tools = ["sheet", "synth", "ocr", "score"]
let package = Package(
  name: "M2", platforms: [.macOS(.v14)],
  targets: [.target(name: "Lib")]
    + tools.map { .executableTarget(name: $0, dependencies: ["Lib"]) }
)
