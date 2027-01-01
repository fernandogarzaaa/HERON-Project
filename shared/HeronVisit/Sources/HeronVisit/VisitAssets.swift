import Foundation
#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import RealityKit
#endif

/// Bundled visit-stage USDZ, HDRI, and PBR maps. Paths stay exact because Package.swift copies `Resources/Assets3D`.
public enum VisitAssets {
    public static let subdirectory = "Assets3D"

    public static let required = [
        "heron_dreamworks.usdz",
        "oak_chair.usdz",
        "macbook.usdz",
        "desk_lamp.usdz",
        "indoor_plant.usdz",
        "coffee_mug.usdz",
        "kloofendal_48d_partly_cloudy_puresky_1k.hdr",
        "kloofendal_48d_partly_cloudy_puresky_1k.png",
        "lakeside_window.jpg",
        "contact_shadow.png",
        "floor_walnut_albedo.jpg",
        "floor_walnut_normal.jpg",
        "floor_walnut_roughness.jpg",
        "floor_flagstone_albedo.jpg",
        "floor_flagstone_normal.jpg",
        "floor_flagstone_roughness.jpg",
        "wall_plaster_albedo.jpg",
        "wall_plaster_normal.jpg",
        "wall_plaster_roughness.jpg",
        "wall_timber_albedo.jpg",
        "wall_timber_normal.jpg",
        "wall_timber_roughness.jpg",
        "desk_walnut_albedo.jpg",
        "desk_walnut_normal.jpg",
        "desk_walnut_roughness.jpg",
        "rug_weave_albedo.jpg",
        "rug_weave_normal.jpg",
        "rug_weave_roughness.jpg",
    ]

    private static let home = home(of: .main) { .module }

    /// The packed Mac app has the files in its own Contents/Resources (packaging/macos/build-app.sh). `Bundle.module` stops the
    /// program there, because that app has no package bundles, so it is asked only where the app has no such folder.
    static func home(of app: Bundle, or package: () -> Bundle) -> Bundle {
        app.url(forResource: subdirectory, withExtension: nil) == nil ? package() : app
    }

    public static func url(_ file: String) -> URL? {
        let name = (file as NSString).deletingPathExtension
        let ext = (file as NSString).pathExtension
        let bundles = [home] + Bundle.allBundles
        for bundle in bundles {
            if let url = bundle.url(forResource: name, withExtension: ext, subdirectory: subdirectory)
                ?? bundle.url(forResource: name, withExtension: ext, subdirectory: "Assets3D")
                ?? bundle.url(forResource: name, withExtension: ext) {
                return url
            }
        }
        return nil
    }

    public static func data(_ file: String) -> Data? {
        guard let url = url(file) else { return nil }
        return try? Data(contentsOf: url)
    }
}

#if (os(iOS) || os(macOS)) && canImport(RealityKit)
@MainActor
extension VisitAssets {
    private static let textures: NSCache<NSString, TextureResource> = {
        let cache = NSCache<NSString, TextureResource>()
        cache.countLimit = 16
        let maxTexels = 16 * 1024 * 1024
        cache.totalCostLimit = maxTexels
        return cache
    }()

    static func texture(_ file: String) -> TextureResource? {
        let key = file as NSString
        if let texture = textures.object(forKey: key) { return texture }
        guard required.contains(file), let url = url(file),
              let texture = try? TextureResource.load(contentsOf: url) else { return nil }
        textures.setObject(texture, forKey: key, cost: texture.width * texture.height)
        return texture
    }
}
#endif
