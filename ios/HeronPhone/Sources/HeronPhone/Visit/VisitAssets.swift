import Foundation

/// Bundled visit-stage USDZ, HDRI, and PBR maps. Paths stay exact because Package.swift copies `Resources`.
public enum VisitAssets {
    public static let subdirectory = "Resources/Assets3D"

    public static let required = [
        "heron_cyber.usdz",
        "cyber_desk.usdz",
        "cyber_chair.usdz",
        "cyber_monitor.usdz",
        "cyber_lamp.usdz",
        "cyber_plant.usdz",
        "cyber_sofa.usdz",
        "cyber_shelf.usdz",
        "wear_hat.usdz",
        "wear_glasses.usdz",
        "wear_cape.usdz",
        "shanghai_bund_1k.hdr",
        "shanghai_bund_1k.png",
        "skyline_night.jpg",
        "floor_walnut_albedo.jpg",
        "floor_walnut_normal.jpg",
        "floor_walnut_roughness.jpg",
        "wall_concrete_albedo.jpg",
        "wall_concrete_normal.jpg",
        "wall_concrete_roughness.jpg",
    ]

    public static func url(_ file: String) -> URL? {
        let name = (file as NSString).deletingPathExtension
        let ext = (file as NSString).pathExtension
        return Bundle.module.url(forResource: name, withExtension: ext, subdirectory: subdirectory)
            ?? Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Assets3D")
            ?? Bundle.module.url(forResource: name, withExtension: ext)
    }

    public static func data(_ file: String) -> Data? {
        guard let url = url(file) else { return nil }
        return try? Data(contentsOf: url)
    }
}
