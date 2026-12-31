import Foundation
import ImageIO
import SceneKit

/// Smaller copies of the pictures inside the sculptures, one for everybody who wears the same one. Several characters at once
/// don't need them in full, and in full they take four times the memory.
enum CompanionPictures {
    static let side = 1024
    private final class Kept: @unchecked Sendable {
        let cache = NSCache<NSURL, CGImage>()
        init() { cache.totalCostLimit = 96 * 1024 * 1024 }
    }
    private static let kept = Kept()

    /// What to draw instead of `contents`. The same thing when it is a color, or a picture that is small already.
    static func small(_ contents: Any?) -> Any? {
        guard let url = contents as? URL else { return contents }
        return picture(url) ?? contents
    }

    /// Reads them ahead, away from the main thread.
    static func prepare(_ scene: SCNScene?) {
        scene?.rootNode.enumerateHierarchy { node, _ in
            for material in node.geometry?.materials ?? [] {
                for property in [material.diffuse, material.normal] { _ = small(property.contents) }
            }
        }
    }

    private static func picture(_ url: URL) -> CGImage? {
        if let known = kept.cache.object(forKey: url as NSURL) { return known }
        guard let data = bytes(url), let source = CGImageSourceCreateWithData(data as CFData, nil),
              let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let wide = facts[kCGImagePropertyPixelWidth] as? Int, let tall = facts[kCGImagePropertyPixelHeight] as? Int,
              max(wide, tall) > side else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: side,
                                        kCGImageSourceShouldCacheImmediately: true]
        guard let made = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        kept.cache.setObject(made, forKey: url as NSURL, cost: made.bytesPerRow * made.height)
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
