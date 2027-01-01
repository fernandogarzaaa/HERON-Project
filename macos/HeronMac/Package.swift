// swift-tools-version: 5.10
import PackageDescription

// No resource bundles (heron-v1.md item 40): `Bundle.module` can't find SwiftPM resource bundles
// inside an app bundle's Contents/Resources, so packaging/macos/build-app.sh copies the 3D files there itself, and icons
// are SF Symbols. The 3D characters are a package of this repository, shared with the iPhone app
// (shared/HeronAvatar), and so is the lake (shared/HeronLake). One outside dependency: Sparkle 2 for auto-updates (docs/designs/sparkle-updater.md), a binary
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
        .package(path: "../../shared/HeronAvatar"),
        .package(path: "../../shared/HeronInspector"),
        .package(path: "../../shared/HeronLake"),
        .package(path: "../../shared/HeronPlaces"),
        .package(path: "../../shared/HeronPractice"),
        .package(path: "../../shared/HeronText"),
        .package(path: "../../shared/HeronVisit"),
    ],
    targets: [
        .target(name: "HeronCore", dependencies: [.product(name: "HeronAvatar", package: "HeronAvatar"), .product(name: "HeronLake", package: "HeronLake"), .product(name: "HeronPractice", package: "HeronPractice"), .product(name: "HeronVisit", package: "HeronVisit"), .product(name: "HeronInspector", package: "HeronInspector")]),
        .target(name: "HeronUI", dependencies: ["HeronCore", .product(name: "HeronText", package: "HeronText"), .product(name: "HeronAvatar", package: "HeronAvatar"), .product(name: "HeronLake", package: "HeronLake"), .product(name: "HeronPlaces", package: "HeronPlaces"), .product(name: "HeronPractice", package: "HeronPractice"), .product(name: "HeronVisit", package: "HeronVisit"), .product(name: "HeronInspector", package: "HeronInspector")]),
        .executableTarget(
            name: "Heron",
            dependencies: ["HeronCore", "HeronUI", .product(name: "HeronPlaces", package: "HeronPlaces"), .product(name: "Sparkle", package: "Sparkle")]
        ),
        .testTarget(name: "HeronCoreTests", dependencies: ["HeronCore", .product(name: "HeronPractice", package: "HeronPractice"), .product(name: "HeronVisit", package: "HeronVisit"), .product(name: "HeronInspector", package: "HeronInspector")]),
        .testTarget(
            name: "HeronUITests",
            dependencies: ["HeronUI", "HeronCore", .product(name: "HeronText", package: "HeronText"), .product(name: "HeronPlaces", package: "HeronPlaces"), .product(name: "HeronPractice", package: "HeronPractice"), .product(name: "HeronVisit", package: "HeronVisit"), .product(name: "HeronInspector", package: "HeronInspector")],
            exclude: ["__Snapshots__"]
        ),
    ]
)
