import Foundation
import ImageIO
import MetalKit
import SceneKit

/// The pictures inside the sculptures, at most 1024 wide and one for everybody who wears the same one. Several characters at
/// once don't need them in full. They go straight to the graphics memory: SceneKit keeps a second copy of what it reads itself.
enum CompanionPictures {
    static let side = 1024
    private final class Kept: @unchecked Sendable {
        let cache = NSCache<NSString, MTLTexture>()
        let loader = MTLCreateSystemDefaultDevice().map(MTKTextureLoader.init(device:))
        init() { cache.totalCostLimit = 64 * 1024 * 1024 }
    }
    private static let kept = Kept()

    /// What to draw instead of `contents`. The same thing when it is not a picture in a file.
    static func small(_ contents: Any?, color: Bool) -> Any? {
        guard let url = contents as? URL else { return contents }
        // The picture on its way to the graphics memory is let go at once.
        return autoreleasepool { picture(url, color: color) } ?? contents
    }

    /// Reads them ahead, away from the main thread.
    static func prepare(_ scene: SCNScene?) {
        scene?.rootNode.enumerateHierarchy { node, _ in
            for material in node.geometry?.materials ?? [] {
                _ = small(material.diffuse.contents, color: true)
                _ = small(material.normal.contents, color: false)
            }
        }
    }

    private static func picture(_ url: URL, color: Bool) -> MTLTexture? {
        let key = (color ? "c " : "n ") + url.absoluteString as NSString
        if let known = kept.cache.object(forKey: key) { return known }
        guard let loader = kept.loader, let data = bytes(url), let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: side,
                                        kCGImageSourceShouldCache: false]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let made = try? loader.newTexture(cgImage: image, options: [
                  .SRGB: color, .generateMipmaps: true, .allocateMipmaps: true,
                  .textureUsage: MTLTextureUsage.shaderRead.rawValue, .textureStorageMode: MTLStorageMode.private.rawValue
              ]) else { return nil }
        kept.cache.setObject(made, forKey: key, cost: made.width * made.height * 16 / 3)
        return made
    }

    /// SceneKit names a picture inside a USDZ by its place in the file: `Fox.usdz?offset=4540160&size=111567`.
    private static func bytes(_ url: URL) -> Data? {
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func number(_ name: String) -> Int? { parts.first { $0.name == name }?.value.flatMap(Int.init) }
        guard let offset = number("offset"), let size = number("size"), offset >= 0, size > 0,
              let file = try? FileHandle(forReadingFrom: URL(fileURLWithPath: url.path)) else { return nil }
        defer { try? file.close() }
        guard (try? file.seek(toOffset: UInt64(offset))) != nil, let data = try? file.read(upToCount: size), data.count == size else { return nil }
        return data
    }
}
