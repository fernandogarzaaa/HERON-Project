// swift-tools-version: 5.10
import PackageDescription

// The lake: its sky, seasons, weather and visitors, shared by the Mac app (macos/HeronMac) and the iPhone app
// (ios/HeronPhone) with its widgets and its Watch app. SwiftUI only, so it builds for the Watch, and no resources,
// because the Mac app can carry no resource bundles. The pictures come from Lake/lake.json, which the browser draws
// too (scripts/embed-lake.sh puts it into LakeFile.swift).
let package = Package(
    name: "HeronLake",
    platforms: [.iOS(.v17), .macOS(.v14), .watchOS(.v10)],
    products: [
        .library(name: "HeronLake", targets: ["HeronLake"]),
    ],
    targets: [
        .target(name: "HeronLake"),
        .testTarget(name: "HeronLakeTests", dependencies: ["HeronLake"]),
    ]
)
