// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "HeronPhone",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "HeronPhone", targets: ["HeronPhone"]),
        // The part that opens notifications runs beside the app and needs only this.
        .library(name: "HeronPush", targets: ["HeronPush"]),
    ],
    dependencies: [
        .package(path: "../../shared/HeronAvatar"),
        .package(path: "../../shared/HeronPlaces"),
    ],
    targets: [
        .target(name: "HeronPush"),
        .target(name: "HeronPhone", dependencies: ["HeronPush", .product(name: "HeronAvatar", package: "HeronAvatar"), .product(name: "HeronPlaces", package: "HeronPlaces")], resources: [.copy("Voices")]),
        .testTarget(name: "HeronPhoneTests", dependencies: ["HeronPhone", "HeronPush"]),
    ]
)
