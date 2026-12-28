// swift-tools-version: 5.10
import PackageDescription

// The 3D characters, shared by the Mac app (macos/HeronMac) and the iPhone app (ios/HeronPhone).
// Everything is made in code: no resources, because the Mac app can carry no resource bundles, and no other package.
// The shapes and movement come from Characters/characters.js, which the browser runs too (scripts/embed-characters.sh puts it
// into CharacterFiles.swift). The Swift code uses SceneKit, JavaScriptCore and SwiftUI only; the few AppKit and UIKit lines are in Platform.swift and AvatarFigure.swift.
let package = Package(
    name: "HeronAvatar",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "HeronAvatar", targets: ["HeronAvatar"]),
    ],
    targets: [
        .target(name: "HeronAvatar", resources: [.copy("Companions")]),
        .testTarget(name: "HeronAvatarTests", dependencies: ["HeronAvatar"]),
    ]
)
