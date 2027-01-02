// swift-tools-version: 5.10
import PackageDescription

// The RealityKit visit companion shared by the iPhone and the Mac: Travel rooms, Dress-Up, feeding,
// PBR finishes, and the DreamWorks figure. Assets3D lives here so both apps draw the same meshes.
let package = Package(
    name: "HeronVisit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "HeronVisit", targets: ["HeronVisit"]),
    ],
    dependencies: [
        .package(path: "../HeronAvatar"),
        .package(path: "../HeronPlaces"),
        .package(path: "../HeronText"),
    ],
    targets: [
        .target(
            name: "HeronVisit",
            dependencies: [
                .product(name: "HeronAvatar", package: "HeronAvatar"),
                .product(name: "HeronPlaces", package: "HeronPlaces"),
                .product(name: "HeronText", package: "HeronText"),
            ],
            resources: [.copy("Assets3D")]
        ),
        .testTarget(name: "HeronVisitTests", dependencies: ["HeronVisit"]),
    ]
)
