#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import CoreGraphics
import Foundation
import HeronAvatar
import RealityKit

@MainActor
enum OutdoorPaint {
    static let daylight = ramp([0xFFE9CD, 0xFFEFD9, 0xC8E6F6, 0x8BC6F2, 0x629ACC])
    static let twilight = ramp([0xDBAB9F, 0x937994, 0x545C86, 0x303D66, 0x151F42])
    static let mist = ramp([0xFFFFFF, 0xEFF5FF, 0xDAE7F8, 0xC9DDF1])
    static let canopy = ramp([0x94AAA2, 0xBDD1C8, 0xD8E4D3, 0xFFF5DA])
    static let water = image(width: 192, height: 768) { canvas in
        let stops: [UInt32] = [0x669BA8, 0x9AC1CC, 0xBECED7, 0x92ABB5, 0x6B929A]
        let colors = stops.map { OfficeColor($0).platformColor.cgColor }
        guard let gradient = CGGradient(colorsSpace: canvas.colorSpace, colors: colors as CFArray,
                                        locations: nil) else { return }
        canvas.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 192, y: 0), options: [])
        for i in 0..<730 {
            let s = CGFloat(i)
            let x = 96 + 95 * sin(s * 19.41)
            let y = CGFloat((173 * i) % 769)
            let span = 9 + 6 * cos(2.45 * s)
            let glint = i.isMultiple(of: 3)
            canvas.setFillColor(gray: glint ? 1 : 0.19, alpha: glint ? 0.55 : 0.14)
            canvas.fillEllipse(in: CGRect(x: x, y: y, width: 1.1 + 0.4 * sin(s), height: span))
        }
    }
    static let turf = grain(contrast: 0.26, grass: true)
    static let sand = grain(contrast: 0.15, grass: false)
    static let snow = grain(contrast: 0.065, grass: false)
    static let ceramic = image(width: 256, height: 256) { canvas in
        for (inset, white): (CGFloat, CGFloat) in [(0, 0.73), (1, 0.78), (2, 0.92), (3, 1)] {
            canvas.setFillColor(gray: white, alpha: 1)
            canvas.fill(CGRect(x: inset, y: inset, width: 256 - 2 * inset, height: 256 - 2 * inset))
        }
    }

    static func sky(_ tint: VisitTint, _ stripe: TextureResource?) -> UnlitMaterial {
        var material = UnlitMaterial()
        material.color = .init(tint: tint, texture: stripe.map { .init($0) })
        return material
    }

    static func solid(_ color: UInt32, roughness: Float = 0.84) -> PhysicallyBasedMaterial {
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: OfficeColor(color).platformColor)
        material.roughness = .init(floatLiteral: roughness)
        material.specular = 0.18
        return material
    }

    private static func image(width: Int, height: Int, draw: (CGContext) -> Void) -> TextureResource? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        draw(context)
        guard let image = context.makeImage() else { return nil }
        return try? TextureResource.generate(from: image, options: .init(semantic: .color))
    }

    private static func ramp(_ colors: [UInt32]) -> TextureResource? {
        image(width: 512, height: 4) { context in
            let paints = colors.map { OfficeColor($0).platformColor.cgColor }
            guard let gradient = CGGradient(colorsSpace: context.colorSpace, colors: paints as CFArray,
                                            locations: nil) else { return }
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 512, y: 0), options: [])
        }
    }

    private static func grain(contrast: CGFloat, grass: Bool) -> TextureResource? {
        image(width: 256, height: 256) { canvas in
            var seed: UInt32 = 9361
            func next() -> CGFloat {
                seed = seed &* 1664525 &+ 1013904223
                return CGFloat(seed >> 16) / 65536
            }
            canvas.setFillColor(gray: 1 - contrast * 0.22, alpha: 1)
            canvas.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
            for _ in 0..<(grass ? 4200 : 7200) {
                let x = 256 * next(), y = 256 * next()
                let white = 1 - contrast * next()
                if grass {
                    canvas.setStrokeColor(gray: white, alpha: 0.85)
                    canvas.setLineWidth(0.7 + next())
                    canvas.move(to: CGPoint(x: x, y: y))
                    canvas.addLine(to: CGPoint(x: x + 8 * next() - 4, y: y + 2 + 5 * next()))
                    canvas.strokePath()
                } else {
                    canvas.setFillColor(gray: white, alpha: 1)
                    canvas.fill(CGRect(x: x, y: y, width: 1.4, height: 1.4))
                }
            }
        }
    }
}
#endif
