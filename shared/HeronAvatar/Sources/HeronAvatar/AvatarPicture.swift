import SceneKit
import Metal
import SwiftUI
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
    /// One for all pictures, so its shaders are made only once.
    private static let renderer = SCNRenderer(device: device, options: nil)

    /// False on a computer that can't draw in 3D.
    public static var canDraw: Bool { device != nil }

    /// The picture if it has been drawn before, without a wait.
    public static func ready(look: AgentLook, mood: AvatarMood = .idle, framing: AvatarFraming = .portrait, pixels: Int) -> CGImage? {
        kept.object(forKey: key(look, mood, framing, side(pixels)))
    }

    /// The same picture as `image`, but the shapes are built away from the main thread.
    public static func load(look: AgentLook, mood: AvatarMood = .idle, framing: AvatarFraming = .portrait, pixels: Int) async -> CGImage? {
        if let known = ready(look: look, mood: mood, framing: framing, pixels: pixels) { return known }
        guard canDraw else { return nil }
        let light = isLight(side(pixels))
        guard let model = await CompanionLibrary.made(look, light: light), !Task.isCancelled else { return nil }
        return draw(look: look, mood: mood, framing: framing, pixels: pixels, model: model)
    }

    private static func shrunk(_ picture: CGImage, to side: Int) -> CGImage? {
        if picture.width == side { return picture }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return picture }
        context.interpolationQuality = .high
        context.draw(picture, in: CGRect(x: 0, y: 0, width: side, height: side))
        return context.makeImage()
    }

    private static func side(_ pixels: Int) -> Int { min(1024, max(16, pixels)) }
    /// Single feathers can't be seen in a small picture.
    private static func isLight(_ side: Int) -> Bool { side <= 300 }

    private static func key(_ look: AgentLook, _ mood: AvatarMood, _ framing: AvatarFraming, _ side: Int) -> NSString {
        var look = look
        look.desk = ""
        return "\(look)|\(mood.rawValue)|\(framing.rawValue)|\(side)" as NSString
    }

    /// A square picture with a clear background, `pixels` wide. nil on a computer that can't draw in 3D. A new look can take
    /// half a second: use `load` or `AvatarStill` where that would hold up the screen.
    public static func image(look: AgentLook, mood: AvatarMood = .idle, framing: AvatarFraming = .portrait, pixels: Int) -> CGImage? {
        draw(look: look, mood: mood, framing: framing, pixels: pixels, model: nil)
    }

    /// Without a `model`, it is built here and now.
    static func draw(look: AgentLook, mood: AvatarMood, framing: AvatarFraming, pixels: Int, model: CharacterModel?) -> CGImage? {
        if let known = ready(look: look, mood: mood, framing: framing, pixels: pixels) { return known }
        guard canDraw else { return nil }
        let side = side(pixels), size = CGSize(width: side, height: side)
        let stage = AvatarStage(look: look, mood: mood, framing: framing, light: isLight(side), now: true, model: model)
        guard stage.isReady else { return nil }
        stage.fit(size)
        stage.step(1, still: true)
        renderer.scene = stage.scene
        renderer.pointOfView = stage.camera
        renderer.autoenablesDefaultLighting = false
        // A small picture is drawn larger and then shrunk, so fur and feathers stay smooth.
        let large = isLight(side) ? CGSize(width: side * 2, height: side * 2) : size
        let drawn = renderer.snapshot(atTime: 0, with: large, antialiasingMode: .multisampling4X)
        (renderer.scene, renderer.pointOfView) = (nil, nil)
        #if canImport(AppKit)
        let whole = drawn.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
        let whole = drawn.cgImage
        #endif
        let picture = whole.flatMap { shrunk($0, to: side) }
        if let picture { kept.setObject(picture, forKey: key(look, mood, framing, side)) }
        return picture
    }
}

/// A still picture of a character that appears as soon as it is drawn. It is decoration, so say who it is in words beside it.
public struct AvatarStill: View {
    struct Wish: Hashable {
        let look: AgentLook, mood: AvatarMood, framing: AvatarFraming, pixels: Int

        func fallback(_ drawn: (wish: Wish, picture: CGImage)?) -> CGImage? {
            drawn?.wish == self ? drawn?.picture : nil
        }
    }

    private let wish: Wish
    @State private var drawn: (wish: Wish, picture: CGImage)?

    /// `pixels` is how wide the picture is made. Give the view a frame of its own.
    public init(look: AgentLook, mood: AvatarMood = .idle, framing: AvatarFraming = .portrait, pixels: Int) {
        wish = Wish(look: look, mood: mood, framing: framing, pixels: pixels)
    }

    public var body: some View {
        ZStack {
            // The last picture stays until the next one is ready.
            if let picture = AvatarPicture.ready(look: wish.look, mood: wish.mood, framing: wish.framing, pixels: wish.pixels) ?? wish.fallback(drawn) {
                Image(decorative: picture, scale: 2).resizable().interpolation(.high)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: wish) {
            if let picture = await AvatarPicture.load(look: wish.look, mood: wish.mood, framing: wish.framing, pixels: wish.pixels), !Task.isCancelled {
                drawn = (wish, picture)
            }
        }
        .accessibilityHidden(true)
    }
}
