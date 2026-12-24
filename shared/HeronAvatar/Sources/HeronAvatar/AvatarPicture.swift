import SceneKit
import Metal
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// Still pictures of a character, for lists and small sizes. Each one is drawn once and kept.
@MainActor
public enum AvatarPicture {
    private static let kept: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 160
        return cache
    }()
    private static let device = MTLCreateSystemDefaultDevice()

    /// A square picture with a clear background, `pixels` wide. nil on a computer that can't draw in 3D.
    public static func image(look: AgentLook, mood: AvatarMood = .idle, framing: AvatarFraming = .portrait, pixels: Int, night: Bool = false) -> CGImage? {
        let side = min(1024, max(16, pixels))
        let key = "\(look)|\(mood.rawValue)|\(framing.rawValue)|\(side)|\(night)" as NSString
        if let known = kept.object(forKey: key) { return known }
        guard let device else { return nil }
        let size = CGSize(width: side, height: side)
        let stage = AvatarStage(look: look, mood: mood, framing: framing, night: night)
        stage.fit(size)
        stage.step(1, still: true)
        let renderer = SCNRenderer(device: device, options: nil)
        renderer.scene = stage.scene
        renderer.pointOfView = stage.camera
        renderer.autoenablesDefaultLighting = false
        let drawn = renderer.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X)
        #if canImport(AppKit)
        let picture = drawn.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
        let picture = drawn.cgImage
        #endif
        if let picture { kept.setObject(picture, forKey: key) }
        return picture
    }
}
