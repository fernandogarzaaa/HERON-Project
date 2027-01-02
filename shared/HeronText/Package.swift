// swift-tools-version: 5.10
import PackageDescription

// The size of Heron's words, for both apps and every package that draws some. No other package, no resources.
let package = Package(
    name: "HeronText",
    platforms: [.macOS(.v14), .iOS(.v17), .watchOS(.v10)],
    products: [.library(name: "HeronText", targets: ["HeronText"])],
    targets: [.target(name: "HeronText")]
)
