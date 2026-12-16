// swift-tools-version: 5.10
import PackageDescription

// No resource bundles (heron-v1.md item 40): `Bundle.module` can't find SwiftPM resource bundles
// inside an app bundle's Contents/Resources, so the avatar is drawn in SwiftUI code and icons are
// SF Symbols. One dependency: Sparkle 2 for auto-updates (docs/designs/sparkle-updater.md), a binary
// framework pinned to one exact release, used only by the app target. packaging/macos/build-app.sh
// copies it into Contents/Frameworks; the release workflow fetches the same release's sign_update.
let package = Package(
    name: "HeronMac",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "HeronCore", targets: ["HeronCore"]),
        .library(name: "HeronUI", targets: ["HeronUI"]),
        .executable(name: "Heron", targets: ["Heron"]),
    ],
    // Keep in step with SPARKLE_VERSION and SPARKLE_SPM_SHA256 in packaging/macos/sparkle-sign.sh.
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"),
    ],
    targets: [
        .target(name: "HeronCore"),
        .target(name: "HeronUI", dependencies: ["HeronCore"]),
        .executableTarget(
            name: "Heron",
            dependencies: ["HeronCore", "HeronUI", .product(name: "Sparkle", package: "Sparkle")]
        ),
        .testTarget(name: "HeronCoreTests", dependencies: ["HeronCore"]),
        .testTarget(
            name: "HeronUITests",
            dependencies: ["HeronUI", "HeronCore"],
            exclude: ["__Snapshots__"]
        ),
    ]
)
