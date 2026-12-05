// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "HeronPhone",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "HeronPhone", targets: ["HeronPhone"]),
    ],
    targets: [
        .target(name: "HeronPhone"),
        .testTarget(name: "HeronPhoneTests", dependencies: ["HeronPhone"]),
    ]
)
