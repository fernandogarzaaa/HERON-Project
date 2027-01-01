// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "HeronPractice",
    platforms: [.macOS(.v14), .iOS(.v17), .watchOS(.v10)],
    products: [.library(name: "HeronPractice", targets: ["HeronPractice"])],
    dependencies: [.package(path: "../HeronAvatar")],
    targets: [
        .target(name: "HeronPractice", dependencies: ["HeronAvatar"]),
        .testTarget(name: "HeronPracticeTests", dependencies: ["HeronPractice"], resources: [.copy("PracticeReply.json")]),
    ]
)
