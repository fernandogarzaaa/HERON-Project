// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "HeronInspector",
    platforms: [.macOS(.v14), .iOS(.v17), .watchOS(.v10)],
    products: [.library(name: "HeronInspector", targets: ["HeronInspector"])],
    dependencies: [.package(path: "../HeronText")],
    targets: [.target(name: "HeronInspector", dependencies: [.product(name: "HeronText", package: "HeronText")])]
)
