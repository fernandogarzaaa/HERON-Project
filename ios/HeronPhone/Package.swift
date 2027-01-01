// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "HeronPhone",
    platforms: [.iOS(.v17), .macOS(.v14), .watchOS(.v10)],
    products: [
        .library(name: "HeronPhone", targets: ["HeronPhone"]),
        // The part that opens notifications runs beside the app and needs only this.
        .library(name: "HeronPush", targets: ["HeronPush"]),
        // What the widgets and the Watch show. It is the only part that also runs on the Watch.
        .library(name: "HeronGlance", targets: ["HeronGlance"]),
    ],
    dependencies: [
        .package(path: "../../shared/HeronAvatar"),
        .package(path: "../../shared/HeronInspector"),
        .package(path: "../../shared/HeronPlaces"),
        .package(path: "../../shared/HeronPractice"),
        .package(path: "../../shared/HeronVisit"),
    ],
    targets: [
        .target(name: "HeronPush"),
        .target(name: "HeronGlance"),
        .target(name: "HeronPhone", dependencies: ["HeronPush", "HeronGlance", .product(name: "HeronAvatar", package: "HeronAvatar"), .product(name: "HeronPlaces", package: "HeronPlaces"), .product(name: "HeronPractice", package: "HeronPractice"), .product(name: "HeronVisit", package: "HeronVisit"), .product(name: "HeronInspector", package: "HeronInspector")], resources: [.copy("Voices")]),
        .testTarget(name: "HeronPhoneTests", dependencies: ["HeronPhone", "HeronPush", "HeronGlance", .product(name: "HeronAvatar", package: "HeronAvatar"), .product(name: "HeronPlaces", package: "HeronPlaces"), .product(name: "HeronPractice", package: "HeronPractice"), .product(name: "HeronVisit", package: "HeronVisit"), .product(name: "HeronInspector", package: "HeronInspector")]),
    ]
)
