#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import Foundation
import HeronPlaces
import ImageIO
import RealityKit
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Warm sunlit lighting that follows `PlaceAtmosphere`. One rig, shared by every RealityKit character stage.
@MainActor
public enum VisitLighting {
    public static func rig(hour: Int = Calendar.current.component(.hour, from: Date())) -> Entity {
        rig(PlaceAtmosphere.make(hour: PlaceHour.at(hour: hour), weather: .clear))
    }

    public static func rig(_ air: PlaceAtmosphere) -> Entity {
        let group = Entity()
        group.name = "lights"
        let key = DirectionalLight()
        let sunHeight = sin(air.sunElevation * .pi / 180)
        key.light.intensity = Float(air.keyIntensity) * (1 - 0.36 * sunHeight)
        key.light.color = VisitPaint.rgb(CGFloat(air.key.r), CGFloat(air.key.g), CGFloat(air.key.b), 1)
        key.shadow = DirectionalLightComponent.Shadow(maximumDistance: 18, depthBias: 1.1)
        key.look(at: SIMD3(0, 0.8, 1.2), from: SIMD3(3.4, 2.2 + sunHeight * 6, 4.8), relativeTo: nil)
        group.addChild(key)

        let fill = DirectionalLight()
        fill.shadow = nil
        fill.light.intensity = Float(air.fillIntensity)
        let bounce = PlaceSwatch(1, 0.88, 0.74)
        fill.light.color = VisitPaint.rgb(
            CGFloat((air.fill.r + bounce.r) / 2),
            CGFloat((air.fill.g + bounce.g) / 2),
            CGFloat((air.fill.b + bounce.b) / 2)
        )
        fill.look(at: SIMD3(0, 1, 1.4), from: SIMD3(-1.4, 1.75, 5), relativeTo: nil)
        group.addChild(fill)

        let lamp = PointLight()
        lamp.light.intensity = SceneLighting.lampIntensity(air)
        lamp.light.color = VisitPaint.rgb(1, 0.82, 0.55, 1)
        lamp.light.attenuationRadius = 5
        lamp.position = SIMD3(-0.86, 1.32, 2.85)
        group.addChild(lamp)

        // Warm golden rim from behind the shoulder, so feathers pick up a film-light edge.
        let rim = DirectionalLight()
        rim.shadow = nil
        rim.light.intensity = Float(air.rimIntensity)
        rim.light.color = VisitPaint.rgb(CGFloat(air.rim.r), CGFloat(air.rim.g), CGFloat(air.rim.b), 1)
        rim.look(at: SIMD3(0, 0.9, 1.2), from: SIMD3(-2.4, 2.8, -1.6), relativeTo: nil)
        group.addChild(rim)
        return group
    }

    public static func camera(visit: VisitPlace, typing: Bool, sheet: Bool, closeUp: Bool, call: Bool = false,
                              crowd: VisitShot = .alone) -> (eye: SIMD3<Float>, aim: SIMD3<Float>, fov: Float) {
        let shot = SceneLighting.camera(visit: visit, typing: typing, sheet: sheet, closeUp: closeUp, call: call, crowd: crowd)
        return (shot.eye, shot.aim, shot.fov)
    }

    /// HDRI lights the PBR materials. The backdrop stays the atmosphere sky, not a photographic skybox.
    public static func present(_ view: ARView, air: PlaceAtmosphere) {
        view.environment.background = .color(VisitPaint.rgb(CGFloat(air.sky.r), CGFloat(air.sky.g), CGFloat(air.sky.b)))
        view.environment.lighting.intensityExponent = Float(log2(max(air.iblIntensity, 0.42)))
        if #available(iOS 18.0, macOS 15.0, *) {
            if let environment {
                view.environment.lighting.resource = environment
                return
            }
            let request = preparing ?? Task { @MainActor in
                defer { preparing = nil }
                guard let image = hdriImage() else { return }
                environment = try? await EnvironmentResource(equirectangular: image)
            }
            preparing = request
            Task { @MainActor [weak view] in
                await request.value
                if let environment { view?.environment.lighting.resource = environment }
            }
        }
    }

    private static var environment: EnvironmentResource?
    private static var preparing: Task<Void, Never>?

    private static func hdriImage() -> CGImage? {
        let url = VisitAssets.url(SceneLighting.hdri) ?? VisitAssets.url(SceneLighting.hdriFallback)
        guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}
#endif
