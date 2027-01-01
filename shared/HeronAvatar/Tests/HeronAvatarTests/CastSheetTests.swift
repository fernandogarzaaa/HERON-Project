import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import HeronAvatar

/// Draws every character the way the apps do. With HERON_CAST_SHEET set to a folder, the pictures are kept there to look at.
@MainActor
final class CastSheetTests: XCTestCase {
    private func write(_ picture: CGImage, _ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["HERON_CAST_SHEET"] else { return }
        let url = URL(fileURLWithPath: folder).appendingPathComponent(name + ".png")
        let file = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(file, picture, nil)
        XCTAssertTrue(CGImageDestinationFinalize(file))
    }

    private func covered(_ picture: CGImage) throws -> Double {
        let side = 64
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(picture, in: CGRect(x: 0, y: 0, width: side, height: side))
        return Double(stride(from: 3, to: pixels.count, by: 4).filter { pixels[$0] > 40 }.count) / Double(side * side)
    }

    func testEveryCharacterFillsItsPictureInFullAndClose() throws {
        try XCTSkipUnless(AvatarPicture.canDraw)
        var looks: [(String, AgentLook)] = []
        for body in AgentLook.bodies {
            var look = AgentLook()
            (look.body, look.wear, look.hair) = (body, "none", "bun")
            if let traits = CompanionBody(rawValue: body)?.traits {
                look.color = AgentLook.colors.first { OfficeColor.named($0) == traits.natural[.coat] } ?? "clay"
                look.outfit = AgentLook.colors.first { OfficeColor.named($0) == traits.natural[.outfit] } ?? "cream"
                look.skin = "s4"
            } else if body == "bear" { (look.color, look.outfit) = ("clay", "cream") }
            looks.append((body, look))
            var dressed = look
            (dressed.color, dressed.outfit, dressed.hat, dressed.glasses, dressed.wear, dressed.mark) = ("#7A5CC0", "rose", "cowboy", "round", "scarf", "star")
            looks.append((body + "-dressed", dressed))
            var other = look
            (other.hat, other.glasses, other.wear, other.face) = ("beanie", "monocle", body == "owl" || body == "dragon" ? "bowtie" : "tie", "moustache")
            other.mark = "star"
            looks.append((body + "-other", other))
        }
        for (glasses, hat, wear) in [("goggles", "flower", "cape"), ("eyepatch", "headphones", "backpack"), ("shades", "tophat", "bowtie")] {
            for body in AgentLook.bodies {
                var look = AgentLook()
                (look.body, look.hair, look.glasses, look.hat, look.wear, look.face) = (body, "curly", glasses, hat, wear, glasses == "shades" ? "beard" : "freckles")
                looks.append((body + "-" + glasses, look))
            }
        }
        for hair in AgentLook.hairs {
            var look = AgentLook()
            (look.body, look.wear, look.hair, look.skin, look.color) = ("person", "none", hair, hair == "long" ? "s1" : "s3", hair == "long" ? "#C98A3C" : "night")
            looks.append(("person-" + hair, look))
        }
        for (name, look) in looks {
            for framing in [AvatarFraming.full, .portrait] {
                let picture = try XCTUnwrap(AvatarPicture.image(look: look, mood: .idle, framing: framing, pixels: 420), name)
                try write(picture, name + "-" + framing.rawValue)
                XCTAssertGreaterThan(try covered(picture), 0.10, name)
            }
        }
    }
}
