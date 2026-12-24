// swift-tools-version: 5.10
import PackageDescription

// The 3D characters, shared by the Mac app (macos/HeronMac) and the iPhone app (ios/HeronPhone).
// Everything is drawn from code: no resources, and no other package. The character code uses
// SceneKit and SwiftUI only; the few AppKit and UIKit lines are in Platform.swift and AvatarFigure.swift.
let package = Package(
    name: "HeronAvatar",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "HeronAvatar", targets: ["HeronAvatar"]),
    ],
    targets: [
        .target(name: "HeronAvatar"),
        .testTarget(name: "HeronAvatarTests", dependencies: ["HeronAvatar"]),
    ]
)
