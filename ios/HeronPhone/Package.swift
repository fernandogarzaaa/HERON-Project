// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "HeronPhone",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "HeronPhone", targets: ["HeronPhone"]),
    ],
    dependencies: [
        .package(path: "../../shared/HeronAvatar"),
    ],
    targets: [
        .target(name: "HeronPhone", dependencies: [.product(name: "HeronAvatar", package: "HeronAvatar")]),
        .testTarget(name: "HeronPhoneTests", dependencies: ["HeronPhone"]),
    ]
)
