import XCTest
import CoreGraphics
import ImageIO
import Metal
import SceneKit
import UniformTypeIdentifiers
import simd
@testable import HeronAvatar

@MainActor
final class HeronAvatarTests: XCTestCase {
    private func look(_ json: String) throws -> AgentLook { try JSONDecoder().decode(AgentLook.self, from: Data(json.utf8)) }

    func test_aMissingChoiceIsThePlainOneAndOnlyTheHeronComesWithAScarf() async throws {
        XCTAssertEqual(try look("{}"), AgentLook())
        XCTAssertEqual(AgentLook().wear, "scarf")
        let old = try look(#"{"body":"robot","color":"reed","outfit":"sky","skin":"s2","hat":"cap","glasses":"none","desk":"lamp"}"#)
        XCTAssertEqual(old.wear, "none")
        XCTAssertEqual(old.hair, "short")
        XCTAssertEqual(old.build, "regular")
        XCTAssertEqual(try look(#"{"body":"heron","wear":"none"}"#).wear, "none", "it can be taken off")
    }

    func test_aColourIsANameOrSixDigits() async throws {
        XCTAssertEqual(OfficeColor.named("lagoon"), .lagoon)
        XCTAssertEqual(OfficeColor.named("#3f7cac"), .slate)
        for wrong in ["", "#fff", "#12345g", "3f7cac0", "#+12345", "mauve"] {
            XCTAssertNil(AgentLook.hex(wrong), wrong)
            XCTAssertEqual(OfficeColor.named(wrong), .slate)
        }
    }

    func test_aSurpriseIsMadeOfKnownChoices() async throws {
        for _ in 0..<200 {
            let l = AgentLook.random()
            XCTAssertNotEqual(l.color, l.outfit)
            for (value, known) in [(l.body, AgentLook.bodies), (l.color, AgentLook.colors), (l.outfit, AgentLook.colors), (l.skin, AgentLook.skins),
                                   (l.hair, AgentLook.hairs), (l.hat, AgentLook.hats), (l.glasses, AgentLook.glassesKinds), (l.face, AgentLook.faces),
                                   (l.wear, AgentLook.wears), (l.mark, AgentLook.marks), (l.build, AgentLook.builds), (l.desk, AgentLook.desks)] {
                XCTAssertTrue(known.contains(value), value)
            }
        }
    }

    func test_shapesFaceOutwards() async throws {
        let shape = OfficeShape()
        shape.box(1, 1, 1, .slate, 0, 0, 0)
        shape.ball(1, .slate, 0, 0, 0)
        shape.cylinder(0.5, 0.7, 1, .slate, 0, 0, 0)
        shape.pill(0.3, 0.5, .slate, 0, 0, 0)
        XCTAssertEqual(shape.points.count, shape.normals.count)
        var i = 0
        while i < shape.indices.count {
            let a = Int(shape.indices[i]), b = Int(shape.indices[i + 1]), c = Int(shape.indices[i + 2])
            let face = simd_cross(shape.points[b] - shape.points[a], shape.points[c] - shape.points[a])
            XCTAssertGreaterThan(simd_dot(face, shape.points[a] + shape.points[b] + shape.points[c]), 0)
            i += 3
        }
    }

    func test_aStillFigureIsInItsPoseAtOnceAndACheerPasses() async throws {
        let stage = AvatarStage(look: AgentLook(), mood: .idle, framing: .full, night: false)
        XCTAssertFalse(stage.show(look: AgentLook(), mood: .idle, night: false), "nothing new is nothing to draw")
        XCTAssertTrue(stage.show(look: AgentLook(), mood: .done, night: false))
        for _ in 0..<30 { stage.step(1 / 30, still: false) }
        XCTAssertEqual(AvatarMood.done.pose, .cheer)
        XCTAssertEqual(AvatarMood.waiting.pose, .wave)
    }

    /// Every choice of every part, on every body that could wear it, makes a shape without a broken number in it.
    func test_everyChoiceHasGeometry() async throws {
        let parts: [(WritableKeyPath<AgentLook, String>, [String])] = [
            (\.color, AgentLook.colors + ["#b5452c"]), (\.outfit, AgentLook.colors + ["#ffffff"]), (\.skin, AgentLook.skins), (\.hair, AgentLook.hairs),
            (\.hat, AgentLook.hats), (\.glasses, AgentLook.glassesKinds), (\.face, AgentLook.faces), (\.wear, AgentLook.wears),
            (\.mark, AgentLook.marks), (\.build, AgentLook.builds), (\.desk, AgentLook.desks),
        ]
        for body in AgentLook.bodies {
            var plain = AgentLook()
            plain.body = body
            plain.wear = "none"
            let bare = Self.points(plain)
            XCTAssertGreaterThan(bare, 500, body)
            for (part, values) in parts {
                for value in values {
                    var l = plain
                    l[keyPath: part] = value
                    let t = CharacterTraits(l)
                    for shape in [CharacterBody.torso(t), CharacterHead(t).shape, CharacterBody.arm(t), CharacterBody.leg(t), CharacterBody.cape(t)] {
                        XCTAssertGreaterThan(shape.indices.count, 0)
                        XCTAssertTrue(shape.points.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }, "\(body) \(value)")
                        XCTAssertTrue(shape.normals.allSatisfy { abs(simd_length($0) - 1) < 0.01 }, "\(body) \(value)")
                    }
                }
            }
            // Something is added to the plain one by everything that is worn.
            let extras: [(WritableKeyPath<AgentLook, String>, [String])] = [
                (\.hat, ["cap", "beanie", "party", "tophat", "wizard", "cowboy", "chef", "graduate", "santa", "crown", "headphones", "flower", "hardhat"]),
                (\.glasses, AgentLook.glassesKinds), (\.face, AgentLook.faces), (\.wear, AgentLook.wears), (\.mark, AgentLook.marks),
            ]
            for (part, values) in extras {
                for value in values where value != "none" {
                    var l = plain
                    l[keyPath: part] = value
                    XCTAssertNotEqual(Self.points(l), bare, "\(value) shows on \(body)")
                }
            }
        }
    }

    private static func points(_ look: AgentLook) -> Int {
        let t = CharacterTraits(look)
        return CharacterBody.torso(t).points.count + CharacterHead(t).shape.points.count
    }

    func test_aFlatPieceFacesTheViewerWhicheverWayItsPointsGo() async throws {
        let pairs = [PlatePair(v2(-1, 1), v2(1, 1)), PlatePair(v2(-1, -1), v2(1, -1))]
        for given in [pairs, Array(pairs.reversed())] {
            let shape = OfficeShape()
            shape.plate(given, .slate, 0, 0, 0)
            var i = 0
            while i < shape.indices.count {
                let a = Int(shape.indices[i]), b = Int(shape.indices[i + 1]), c = Int(shape.indices[i + 2])
                let face = simd_cross(shape.points[b] - shape.points[a], shape.points[c] - shape.points[a])
                let middle = (shape.points[a] + shape.points[b] + shape.points[c]) / 3 - v3(0, 0, -0.0075)
                XCTAssertGreaterThan(simd_dot(face, middle), 0)
                i += 3
            }
        }
    }

    /// Everything a look can name is drawn, on a clear background.
    func test_everyChoiceMakesAPicture() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no 3D here") }
        for body in AgentLook.bodies {
            var l = AgentLook()
            l.body = body
            let picture = try XCTUnwrap(AvatarPicture.image(look: l, framing: .full, pixels: 96))
            XCTAssertEqual(picture.width, 96)
            XCTAssertEqual(try alpha(picture, 0.02, 0.02), 0, "the corner is clear")
            XCTAssertGreaterThan(try alpha(picture, 0.5, 0.5), 200, "\(body) stands in the middle")
        }
        let first = AvatarPicture.image(look: AgentLook(), pixels: 64), again = AvatarPicture.image(look: AgentLook(), pixels: 64)
        XCTAssertTrue(first === again, "drawn once and kept")
    }

    private func alpha(_ picture: CGImage, _ x: Double, _ y: Double) throws -> Int {
        let w = picture.width, h = picture.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        try bytes.withUnsafeMutableBytes { raw in
            let context = try XCTUnwrap(CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(picture, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return Int(bytes[(Int(y * Double(h)) * w + Int(x * Double(w))) * 4 + 3])
    }

    // MARK: Pictures for a reviewer, when `HERON_PROOF_DIR` names a folder

    func test_renderTheCharacters() async throws {
        guard let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty else { throw XCTSkip("HERON_PROOF_DIR is not set") }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func save(_ look: AgentLook, _ mood: AvatarMood, _ framing: AvatarFraming, _ name: String, night: Bool = false) throws {
            let picture = try XCTUnwrap(AvatarPicture.image(look: look, mood: mood, framing: framing, pixels: 512, night: night))
            let url = dir.appendingPathComponent(name + ".png") as CFURL
            let file = try XCTUnwrap(CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(file, picture, nil)
            XCTAssertTrue(CGImageDestinationFinalize(file))
        }
        for mood in AvatarMood.allCases {
            try save(AgentLook(), mood, .portrait, "heron-\(mood.rawValue)")
            try save(AgentLook(), mood, .full, "heron-\(mood.rawValue)-full", night: true)
        }
        for body in AgentLook.bodies {
            var l = AgentLook()
            l.body = body
            l.wear = "none"
            try save(l, .idle, .full, "body-\(body)")
        }
        let parts: [(String, WritableKeyPath<AgentLook, String>, [String])] = [
            ("hat", \.hat, AgentLook.hats), ("glasses", \.glasses, AgentLook.glassesKinds), ("face", \.face, AgentLook.faces),
            ("wear", \.wear, AgentLook.wears), ("mark", \.mark, AgentLook.marks), ("build", \.build, AgentLook.builds), ("hair", \.hair, AgentLook.hairs),
        ]
        for (name, part, values) in parts {
            for value in values {
                var l = AgentLook()
                l.body = "person"
                l.wear = "none"
                l[keyPath: part] = value
                try save(l, .idle, .full, "\(name)-\(value)")
            }
        }
    }
}
