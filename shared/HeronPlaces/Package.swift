// swift-tools-version: 5.10
import PackageDescription

// The places Heron and the bots can live in besides their lake: what may be chosen, and the painted part of it. SwiftUI only,
// and no resources, because the Mac app can carry no resource bundles. Everything comes from Places/places.json, which the
// core reads too (src/places.rs); scripts/embed-places.sh puts it into PlaceFile.swift. The 3D part is built by the app that shows it.
let package = Package(
    name: "HeronPlaces",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "HeronPlaces", targets: ["HeronPlaces"]),
    ],
    targets: [
        .target(name: "HeronPlaces"),
        .testTarget(name: "HeronPlacesTests", dependencies: ["HeronPlaces"]),
    ]
)
