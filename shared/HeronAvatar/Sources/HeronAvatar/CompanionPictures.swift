import Foundation
import ImageIO
import Metal
import SceneKit

/// The pictures inside the sculptures, at most 1024 wide and one for everybody who wears the same one. Several characters at
/// once don't need them in full. They go straight to the graphics memory: SceneKit keeps a second copy of what it reads itself.
enum CompanionPictures {
    static let side = 1024
    private final class Kept: @unchecked Sendable {
        let cache = NSCache<NSString, MTLTexture>()
        let queue = MTLCreateSystemDefaultDevice()?.makeCommandQueue()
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
        guard let data = bytes(url), let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: side,
                                        kCGImageSourceShouldCache: false]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let made = upload(image, color: color) else { return nil }
        kept.cache.setObject(made, forKey: key, cost: made.width * made.height * 16 / 3)
        return made
    }

    private static func upload(_ image: CGImage, color: Bool) -> MTLTexture? {
        let (wide, tall) = (image.width, image.height)
        // The numbers of a normal map must arrive as they are, so its own space is used and nothing is converted.
        guard let queue = kept.queue, let space = color ? CGColorSpace(name: CGColorSpace.sRGB) : image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
              let paper = CGContext(data: nil, width: wide, height: tall, bitsPerComponent: 8, bytesPerRow: wide * 4, space: space,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        // SceneKit reads its own pictures from the bottom up.
        paper.translateBy(x: 0, y: CGFloat(tall))
        paper.scaleBy(x: 1, y: -1)
        paper.draw(image, in: CGRect(x: 0, y: 0, width: wide, height: tall))
        let shape = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: color ? .rgba8Unorm_srgb : .rgba8Unorm, width: wide, height: tall, mipmapped: true)
        shape.usage = .shaderRead
        shape.storageMode = .shared
        #if os(macOS)
        if !queue.device.hasUnifiedMemory { shape.storageMode = .managed }
        #endif
        guard let pixels = paper.data, let made = queue.device.makeTexture(descriptor: shape),
              let work = queue.makeCommandBuffer(), let copy = work.makeBlitCommandEncoder() else { return nil }
        made.replace(region: MTLRegionMake2D(0, 0, wide, tall), mipmapLevel: 0, withBytes: pixels, bytesPerRow: wide * 4)
        if made.mipmapLevelCount > 1 { copy.generateMipmaps(for: made) }
        copy.endEncoding()
        work.commit()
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
