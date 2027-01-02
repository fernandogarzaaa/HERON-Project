// swift-tools-version: 5.10
import PackageDescription

// The 3D characters, shared by the Mac app (macos/HeronMac) and the iPhone app (ios/HeronPhone).
// The sculptures are in Companions. The Mac app can carry no resource bundles, so packaging/macos/build-app.sh copies that folder.
// No other package but the text sizes (shared/HeronText).
// The shapes and movement come from Characters/characters.js, which the browser runs too (scripts/embed-characters.sh puts it
// into CharacterFiles.swift). The Swift code uses SceneKit, JavaScriptCore and SwiftUI only; the few AppKit and UIKit lines are in Platform.swift and AvatarFigure.swift.
let package = Package(
    name: "HeronAvatar",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "HeronAvatar", targets: ["HeronAvatar"]),
    ],
    dependencies: [.package(path: "../HeronText")],
    targets: [
        .target(name: "HeronAvatar", dependencies: [.product(name: "HeronText", package: "HeronText")], resources: [.copy("Companions")]),
        .testTarget(name: "HeronAvatarTests", dependencies: ["HeronAvatar"]),
    ]
)
