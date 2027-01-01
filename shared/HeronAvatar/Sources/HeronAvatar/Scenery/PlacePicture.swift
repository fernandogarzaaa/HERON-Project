import CoreGraphics
import Metal
import SceneKit
import SwiftUI
import simd
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// Still pictures of the 3D places, for what can't run a scene: a widget, the Watch, a card that is shared as a picture.
/// A character in one is lit by the same place and hour, so the two are one photograph.
@MainActor
public enum PlacePicture {
    /// False keeps the flat drawings, as before, so a test can put the two side by side.
    public static var isOn = true
    /// A computer that can't draw in 3D keeps the flat drawings.
    public static var canDraw: Bool { isOn && AvatarPicture.canDraw }

    private static let kept: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 24
        return cache
    }()
    private static let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
    /// The last stage, so several moods of one character in one place build that place once.
    private static var held: (key: String, stage: AvatarStage)?

    /// Lets go of the last stage and the place built for it.
    public static func rest() { held = nil }

    // MARK: A character

    /// A square picture of a character standing in a place. The head is near the top and the feet are at 0.72 of the
    /// height, so words fit on the calm water below.
    public static func standing(look: AgentLook, mood: AvatarMood, in place: AvatarScenery, pixels: Int) async -> CGImage? {
        guard canDraw, PlaceScenery.has(place.scene), let model = await CompanionLibrary.made(look, light: false), !Task.isCancelled else { return nil }
        return character(look: look, mood: mood, place: place, pixels: pixels, standing: true, model: model)
    }

    /// A character alone on a clear background, lit by a place, with a soft shadow under its feet: to lay on that place's
    /// `backdrop`.
    public static func figure(look: AgentLook, mood: AvatarMood, in place: AvatarScenery, pixels: Int) async -> CGImage? {
        guard canDraw, let model = await CompanionLibrary.made(look, light: false), !Task.isCancelled else { return nil }
        return character(look: look, mood: mood, place: place, pixels: pixels, standing: false, model: model)
    }

    /// The same as `figure`, built here and now, for a picture that is drawn at once.
    public static func figureNow(look: AgentLook, mood: AvatarMood, in place: AvatarScenery, pixels: Int) -> CGImage? {
        guard canDraw else { return nil }
        return character(look: look, mood: mood, place: place, pixels: pixels, standing: false, model: nil)
    }

    private static func character(look: AgentLook, mood: AvatarMood, place: AvatarScenery, pixels: Int, standing: Bool, model: CharacterModel?) -> CGImage? {
        let side = min(1024, max(16, pixels))
        let about = "\(look)|\(place.scene)|\(place.hour)|\(place.colors.joined())|\(standing)"
        let key = "\(about)|\(mood.rawValue)|\(side)" as NSString
        if let known = kept.object(forKey: key) { return known }
        let stage: AvatarStage
        if let held, held.key == about {
            stage = held.stage
            stage.show(look: look, mood: mood)
        } else {
            stage = AvatarStage(look: look, mood: mood, framing: .full, light: false, now: true, model: model)
            if standing {
                stage.surround(place)
            } else {
                stage.shine(PlaceScenery.light(place.scene, hour: place.hour, colors: place.colors))
            }
            stage.scene.rootNode.addChildNode(shadow())
            held = (about, stage)
        }
        guard stage.isReady else { return nil }
        stage.fit(CGSize(width: side, height: side))
        stage.step(1, still: true)
        if standing, let shape = model, let lens = stage.camera.camera {
            // Further round the character than on a call, and a little lower, so the water lies under its feet.
            let wider: Float = 1.45, feet: Float = 0.72
            let framing = shape.framing(.full)
            lens.fieldOfView = CGFloat(2 * atan(tan(11 * Float.pi / 180) * wider) * 180 / .pi)
            stage.camera.simdPosition.y -= framing.middle - (feet - 0.5) * wider * framing.height
        }
        let picture = draw(stage.scene, from: stage.camera, width: side, height: side, larger: 2, opaque: standing)
        if let picture { kept.setObject(picture, forKey: key) }
        return picture
    }

    /// A soft dark patch under the feet.
    static func shadow() -> SCNNode {
        let plane = SCNPlane(width: 0.75, height: 0.45)
        let paint = SCNMaterial()
        paint.lightingModel = .constant
        if let space = CGColorSpace(name: CGColorSpace.sRGB),
           let c = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
           let fade = CGGradient(colorsSpace: space, colors: [CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.42), CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0)] as CFArray, locations: [0, 1]) {
            c.drawRadialGradient(fade, startCenter: CGPoint(x: 32, y: 32), startRadius: 0, endCenter: CGPoint(x: 32, y: 32), endRadius: 32, options: [])
            paint.diffuse.contents = c.makeImage()
        }
        paint.writesToDepthBuffer = false
        plane.materials = [paint]
        let node = SCNNode(geometry: plane)
        node.simdPosition = SIMD3<Float>(0, 0.002, 0)
        node.simdEulerAngles = SIMD3<Float>(-.pi / 2, 0, 0)
        node.castsShadow = false
        node.renderingOrder = 2
        return node
    }

    // MARK: A place alone

    /// A place without anyone, `width` by `height` pixels. `horizon` and `feet` (where someone would stand) are parts of
    /// the height from the top, and `tall` is how much of the height a character 1.8 metres high would take there. The
    /// camera follows from these, so characters laid on top stand on its ground. nil where there is no such place.
    public static func backdrop(of place: AvatarScenery, width: Int, height: Int, horizon: CGFloat, feet: CGFloat, tall: CGFloat) -> CGImage? {
        guard canDraw, width > 0, height > 0, tall > 0 else { return nil }
        let key = "\(place.scene)|\(place.hour)|\(place.colors.joined())|\(width)|\(height)|\(horizon)|\(feet)|\(tall)" as NSString
        if let known = kept.object(forKey: key) { return known }
        guard let built = PlaceScenery.build(place.scene, hour: place.hour, colors: place.colors),
              let light = PlaceScenery.light(place.scene, hour: place.hour, colors: place.colors) else { return nil }
        let scene = SCNScene()
        scene.rootNode.addChildNode(built.node)
        scene.background.contents = built.sky
        scene.fogColor = built.air
        scene.fogStartDistance = built.airFrom
        scene.fogEndDistance = built.airTo
        scene.fogDensityExponent = 1.4
        AvatarCharacter.light(scene, place: light)
        // As bright as the lake itself.
        scene.lightingEnvironment.intensity = light.environmentStrength * (0.76 / 0.62)
        for (color, strength, from) in [(light.sun, light.sunStrength, v3(5, 8.8, 8.8)), (light.rim, light.rimStrength, v3(-2.6, 3, -3.4))] {
            let lamp = SCNLight()
            lamp.type = .directional
            lamp.color = color
            lamp.intensity = strength
            let node = SCNNode()
            node.light = lamp
            node.simdPosition = from
            node.simdLook(at: v3(0, 0.8, -2.2))
            scene.rootNode.addChildNode(node)
        }
        // The camera of the lake: 7 metres from whoever stands there.
        let far: Float = 7, high = Float(height), half = high / 2
        let focal = Float(tall) * high * far / 1.8
        let pitch = atan((half - Float(horizon) * high) / focal)
        let lens = SCNCamera()
        lens.projectionDirection = .vertical
        lens.fieldOfView = CGFloat(2 * atan(half / focal) * 180 / .pi)
        lens.zNear = 0.5
        lens.zFar = 460
        lens.wantsDepthOfField = true
        lens.focusDistance = CGFloat(far)
        let ratio = tan(18 * Float.pi / 180) * focal / half
        lens.fStop = CGFloat(1.1 * ratio * ratio)
        lens.focalBlurSampleCount = 16
        lens.apertureBladeCount = 7
        let eye = SCNNode()
        eye.camera = lens
        eye.simdPosition = v3(0, PlaceScenery.waterLevel + Float(feet - horizon) * high / focal * far, far)
        eye.simdEulerAngles = SIMD3<Float>(-pitch, 0, 0)
        scene.rootNode.addChildNode(eye)
        let picture = draw(scene, from: eye, width: width, height: height, larger: 1, opaque: true)
        if let picture { kept.setObject(picture, forKey: key) }
        return picture
    }

    private static func draw(_ scene: SCNScene, from camera: SCNNode, width: Int, height: Int, larger: Int, opaque: Bool) -> CGImage? {
        renderer.scene = scene
        renderer.pointOfView = camera
        renderer.autoenablesDefaultLighting = false
        let drawn = renderer.snapshot(atTime: 0, with: CGSize(width: width * larger, height: height * larger), antialiasingMode: .multisampling4X)
        (renderer.scene, renderer.pointOfView) = (nil, nil)
        #if canImport(AppKit)
        let whole = drawn.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
        let whole = drawn.cgImage
        #endif
        // Brought to the exact size, and without a see-through channel where there is nothing to see through: smaller files.
        let alpha: CGImageAlphaInfo = opaque ? .noneSkipLast : .premultipliedLast
        guard let whole, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: alpha.rawValue) else { return nil }
        c.interpolationQuality = .high
        c.draw(whole, in: CGRect(x: 0, y: 0, width: width, height: height))
        return c.makeImage()
    }
}

/// A moving character on nothing, lit by a place, with a soft shadow under its feet: for a view that has that place's
/// `PlacePicture.backdrop` behind it. It is decoration, so say its state in words beside it.
public struct PlaceLitFigure: View {
    let look: AgentLook
    let mood: AvatarMood
    let place: AvatarScenery
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(look: AgentLook, mood: AvatarMood, in place: AvatarScenery) {
        self.look = look
        self.mood = mood
        self.place = place
    }

    public var body: some View {
        LitHost(look: look, mood: mood, place: place, still: reduceMotion)
            // Another hour is another light.
            .id(place.hour + place.colors.joined())
            .accessibilityHidden(true)
    }
}

private struct LitHost {
    let look: AgentLook
    let mood: AvatarMood
    let place: AvatarScenery
    let still: Bool

    @MainActor func make() -> FigureCanvas {
        let stage = AvatarStage(look: look, mood: mood, framing: .full, light: false)
        stage.shine(PlaceScenery.light(place.scene, hour: place.hour, colors: place.colors))
        stage.scene.rootNode.addChildNode(PlacePicture.shadow())
        return FigureCanvas(look: look, mood: mood, framing: .full, voice: nil, still: still, prepared: stage)
    }
    @MainActor func apply(to view: FigureCanvas) {
        view.show(look: look, mood: mood, framing: .full, voice: nil, still: still)
    }
}

#if canImport(AppKit)
extension LitHost: NSViewRepresentable {
    func makeNSView(context: Context) -> FigureCanvas { make() }
    func updateNSView(_ view: FigureCanvas, context: Context) { apply(to: view) }
    static func dismantleNSView(_ view: FigureCanvas, coordinator: ()) { view.stop() }
}
#else
extension LitHost: UIViewRepresentable {
    func makeUIView(context: Context) -> FigureCanvas { make() }
    func updateUIView(_ view: FigureCanvas, context: Context) { apply(to: view) }
    static func dismantleUIView(_ view: FigureCanvas, coordinator: ()) { view.stop() }
}
#endif
