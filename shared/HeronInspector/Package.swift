// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "HeronInspector",
    platforms: [.macOS(.v14), .iOS(.v17), .watchOS(.v10)],
    products: [.library(name: "HeronInspector", targets: ["HeronInspector"])],
    targets: [.target(name: "HeronInspector")]
)
