import XCTest
import CoreGraphics
import ImageIO
import JavaScriptCore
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

    func testAStillNeverFallsBackToAnotherPortraitWhileItsImageIsUnavailable() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let initial = AvatarStill.Wish(look: AgentLook(), mood: .idle, framing: .portrait, pixels: 96)
        let drawn = (wish: initial, picture: image)
        XCTAssertTrue(initial.fallback(drawn) === image)
        XCTAssertNil(initial.fallback(nil))
        var fox = AgentLook()
        fox.body = "fox"
        XCTAssertNil(AvatarStill.Wish(look: fox, mood: .idle, framing: .portrait, pixels: 96).fallback(drawn))
        XCTAssertNil(AvatarStill.Wish(look: AgentLook(), mood: .speaking, framing: .portrait, pixels: 96).fallback(drawn))
        XCTAssertNil(AvatarStill.Wish(look: AgentLook(), mood: .idle, framing: .full, pixels: 96).fallback(drawn))
        XCTAssertNil(AvatarStill.Wish(look: AgentLook(), mood: .idle, framing: .portrait, pixels: 192).fallback(drawn))
    }

    func test_aStillFigureIsInItsPoseAtOnceAndACheerPasses() async throws {
        let stage = AvatarStage(look: AgentLook(), mood: .idle, framing: .full, light: true)
        XCTAssertFalse(stage.show(look: AgentLook(), mood: .idle), "nothing new is nothing to draw")
        XCTAssertTrue(stage.show(look: AgentLook(), mood: .done))
        for _ in 0..<30 { stage.step(1 / 30, still: false) }
        XCTAssertEqual(AvatarMood.done.pose, .cheer)
        XCTAssertEqual(AvatarMood.waiting.pose, .wave)
    }

    // MARK: Speech

    /// Sound a syllable at a time: a vowel for a tenth of a second or two, then silence.
    private func syllables(_ levels: [Float], tone: Float = 220) -> [Float] {
        levels.flatMap { level in
            (0..<4_800).map { i in level * sin(2 * .pi * tone * Float(i) / 24_000) } + [Float](repeating: 0, count: 4_800)
        }
    }

    func test_theMouthOpensOnSoundAndClosesInPauses() {
        let motion = SpeechMotion(samples: syllables([0.3, 0.3, 0.3]), rate: 24_000)
        XCTAssertEqual(motion.duration, 1.2, accuracy: 0.03)
        for syllable in 0..<3 {
            XCTAssertGreaterThan(motion.mouth(at: Double(syllable) * 0.4 + 0.12).open, 0.7)
            XCTAssertLessThan(motion.mouth(at: Double(syllable) * 0.4 + 0.36).open, 0.1)
        }
        XCTAssertEqual(motion.mouth(at: -1), .closed)
        XCTAssertEqual(motion.mouth(at: 60), .closed)
        let quiet = SpeechMotion(samples: syllables([0.03, 0.03, 0.03]), rate: 24_000)
        XCTAssertGreaterThan(quiet.mouth(at: 0.12).open, 0.7, "a quiet voice moves its mouth as much")
    }

    func test_aHissKeepsTheMouthNearlyClosedAndWeightShows() {
        var hiss = syllables([0.3, 0.3])
        for i in 9_600..<14_400 { hiss[i] = i % 4 < 2 ? 0.3 : -0.3 }
        let mixed = SpeechMotion(samples: hiss, rate: 24_000)
        XCTAssertLessThan(mixed.mouth(at: 0.52).open, mixed.mouth(at: 0.12).open * 0.6)
        let weighty = SpeechMotion(samples: syllables([0.12, 0.12, 0.4, 0.12]), rate: 24_000)
        XCTAssertGreaterThan(weighty.mouth(at: 0.95).stress, 0.5)
    }

    func test_nothingInTheSoundIsNoMovement() {
        XCTAssertEqual(SpeechMotion(samples: [], rate: 24_000).frames, [])
        XCTAssertEqual(SpeechMotion(samples: [Float](repeating: 0, count: 2_400), rate: 24_000).frames.map(\.open).max(), 0)
    }

    func test_aShortSoundInALongPauseMovesTheMouthAndAClickDoesNot() {
        func pause(with sound: [Float], at start: Int) -> [Float] {
            var all = [Float](repeating: 0, count: 48_000)
            all.replaceSubrange(start..<start + sound.count, with: sound)
            return all
        }
        for level: Float in [0.3, 0.01] {
            let word = (0..<2_400).map { level * sin(2 * .pi * 180 * Float($0) / 24_000) }
            let short = SpeechMotion(samples: pause(with: word, at: 24_000), rate: 24_000)
            XCTAssertGreaterThan(short.mouth(at: 1.06).open, 0.7, "a word of a tenth of a second, \(level) loud")
            XCTAssertLessThan(short.mouth(at: 0.5).open, 0.05)
            XCTAssertLessThan(short.mouth(at: 1.6).open, 0.05)
        }
        let click = SpeechMotion(samples: pause(with: [Float](repeating: 0.9, count: 120), at: 24_000), rate: 24_000)
        XCTAssertEqual(click.frames.map(\.open).max(), 0)
    }

    /// A surface that shows one side has to turn it out, or it is lit from behind.
    func test_ringsAndWebbedFeetTurnTheirSurfaceOut() throws {
        let frog = try XCTUnwrap(CharacterWorkshop.shared.model(try look(#"{"body":"frog"}"#), light: false))
        for name in ["legL", "legR"] {
            let rest = try XCTUnwrap(frog.bones.first { $0.name == name }).rest.y
            var count = 0
            for part in frog.parts where part.bone == name {
                for (place, way) in zip(part.places, part.facing) where abs(place.y + rest - 0.017) < 0.0001 && abs(abs(way.y) - 1) < 0.001 {
                    XCTAssertGreaterThan(way.y, 0, name)
                    count += 1
                }
            }
            XCTAssertGreaterThanOrEqual(count, 91, name)
        }
        let script = try XCTUnwrap(JSContext())
        script.evaluateScript(CharacterFiles.script.replacingOccurrences(of: "return { build, actor,", with: "return { ringOf, build, actor,"))
        let ring = try XCTUnwrap(script.evaluateScript("(() => { const g = HeronCharacters.ringOf(1, .2); let inward = 0; for (let k = 0; k < g.p.length; k += 3) { const l = Math.hypot(g.p[k], g.p[k + 1]); if ((g.p[k] - g.p[k] / l) * g.n[k] + (g.p[k + 1] - g.p[k + 1] / l) * g.n[k + 1] + g.p[k + 2] * g.n[k + 2] <= 0) inward++; } return [g.p.length / 3, inward]; })()")?.toArray() as? [Int])
        XCTAssertGreaterThan(ring[0], 100)
        XCTAssertEqual(ring[1], 0, "every point of a ring faces away from its middle line")
    }

    // MARK: Shapes and movement

    /// Every body has a shape for every choice of every part, without a broken number in it. Each choice is tried on one body.
    func test_everyChoiceHasGeometry() async throws {
        let script = try XCTUnwrap(CharacterScript())
        let parts: [(WritableKeyPath<AgentLook, String>, [String])] = [
            (\.color, ["#b5452c"]), (\.hair, AgentLook.hairs), (\.hat, AgentLook.hats), (\.glasses, AgentLook.glassesKinds),
            (\.face, AgentLook.faces), (\.wear, AgentLook.wears), (\.mark, AgentLook.marks), (\.build, AgentLook.builds),
        ]
        var looks: [AgentLook] = AgentLook.bodies.map { body in
            var l = AgentLook()
            l.body = body
            l.wear = "none"
            return l
        }
        for (part, values) in parts {
            for (i, value) in values.enumerated() {
                var l = looks[i % AgentLook.bodies.count]
                l[keyPath: part] = value
                looks.append(l)
            }
        }
        for look in looks {
            let name = "\(look)", model = try XCTUnwrap(script.build(look, light: true), name)
            XCTAssertGreaterThan(model.parts.count, 3, name)
            XCTAssertGreaterThan(model.top, 1, name)
            let bones = Set(model.bones.map(\.name))
            for part in model.parts {
                XCTAssertTrue(bones.contains(part.bone), part.bone)
                XCTAssertTrue(CharacterSurface.names.contains(part.material), part.material)
                XCTAssertGreaterThan(part.corners.count, 0)
                XCTAssertEqual(part.spots.count, part.places.count)
                XCTAssertTrue(part.corners.allSatisfy { Int($0) < part.places.count }, name)
                XCTAssertTrue(part.places.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }, name)
                XCTAssertTrue(part.facing.allSatisfy { abs(simd_length($0) - 1) < 0.02 }, name)
            }
        }
    }

    func test_everyPoseAndReactionMovesTheBody() async throws {
        let model = try XCTUnwrap(CharacterWorkshop.shared.model(AgentLook(), light: true)), motion = try XCTUnwrap(CharacterMotion(model))
        func step(_ pose: String, _ time: Float, still: Bool = false, mouth: AvatarMouth? = nil) -> [CharacterMotion.Joint] {
            motion.step(pose, seated: pose == "sit", time: time, dt: 1 / 30, still: still, mouth: mouth, owner: nil, eye: nil)
            return motion.joints
        }
        let start = step("stand", 0, still: true)
        XCTAssertEqual(start.count, model.bones.count)
        for pose in OfficePose.allCases where pose != .stand && pose != .away {
            let joints = step(pose.rawValue, 0.6, still: true), bend = motion.bend
            XCTAssertTrue(joints.allSatisfy { $0.place.x.isFinite && $0.place.y.isFinite && abs($0.turn.length - 1) < 0.01 }, pose.rawValue)
            _ = step("stand", 0, still: true)
            XCTAssertTrue(bend != motion.bend || zip(joints, start).contains { simd_distance($0.place, $1.place) > 0.001 || abs(simd_dot($0.turn, $1.turn)) < 0.9999 },
                          "\(pose) looks like standing")
        }
        motion.react("plunge", at: 0)
        var moments: [String] = []
        for i in 0..<240 {
            _ = step("stand", Float(i) / 30)
            moments += motion.events()
        }
        XCTAssertEqual(moments, ["splash", "rise"])
    }

    func test_aFrameIsCheapToWorkOut() async throws {
        let model = try XCTUnwrap(CharacterWorkshop.shared.model(AgentLook(), light: true)), motion = try XCTUnwrap(CharacterMotion(model))
        let start = CACurrentMediaTime()
        for i in 0..<300 { motion.step("talk", seated: false, time: Float(i) / 60, dt: 1 / 60, still: false, mouth: nil, owner: nil, eye: nil) }
        let each = (CACurrentMediaTime() - start) / 300
        print("one movement step takes \(Int(each * 1_000_000)) microseconds")
        XCTAssertLessThan(each, 0.004, "five characters must fit in one picture")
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
        let loaded = await AvatarPicture.load(look: AgentLook(), pixels: 64)
        XCTAssertTrue(first === loaded)
    }

    func testACharacterThatCouldNotBeBuiltLeavesNoPictureBehind() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no 3D here") }
        var look = AgentLook()
        look.color = "#123457"
        let good = try XCTUnwrap(CharacterWorkshop.shared.model(look, light: true))
        let broken = CharacterModel(bones: good.bones, parts: good.parts, stretch: good.stretch, eye: good.eye, top: good.top, wide: good.wide,
                                    low: good.low, high: good.high, chest: good.chest, plan: "")
        XCTAssertNil(AvatarPicture.draw(look: look, mood: .idle, framing: .portrait, pixels: 64, model: broken))
        XCTAssertNil(AvatarPicture.ready(look: look, pixels: 64))
        let picture = try XCTUnwrap(AvatarPicture.image(look: look, pixels: 64))
        XCTAssertGreaterThan(try alpha(picture, 0.5, 0.5), 200)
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

    // MARK: The office

    func test_everyStyleOfTheRoomCanBeBuiltAndDrawn() async throws {
        let planner = await OfficePlanner.shared, choices = await planner.choices, first = await planner.first
        XCTAssertEqual(choices.styles.count, 7)
        XCTAssertGreaterThan(choices.kinds.count, 25)
        for style in choices.styles {
            let plan = await planner.style(first, style.key, furniture: true)
            for rows in [2, 3] {
                let made = await planner.build(plan, rows: rows, night: true)
                let built = try XCTUnwrap(made, style.key)
                XCTAssertEqual(built.desks.count, rows * 4, style.key)
                XCTAssertFalse(built.waits.isEmpty || built.seats.isEmpty || built.idle.isEmpty, style.key)
                XCTAssertEqual(built.grid.shut.count, built.grid.w * built.grid.h, style.key)
                XCTAssertEqual(built.standing.count, built.pieces.count, style.key)
            }
            let brief = await planner.brief(plan), again = await planner.read(brief)
            XCTAssertEqual(again, plan, "\(style.key) is the same after saving")
        }
        for kind in choices.kinds {
            let picture = await OfficeThing.image(kind.key, in: first, pixels: 96)
            XCTAssertNotNil(picture, kind.name)
        }
    }

    func test_onlyTheRoomsClayHasGrainAndShade() async throws {
        let planner = await OfficePlanner.shared, first = await planner.first
        let made = await planner.build(first, rows: 2, night: true)
        let built = try XCTUnwrap(made)
        let width = try XCTUnwrap(OfficeFurniture.boards(built), "the first room has a floor of boards")
        XCTAssertGreaterThan(width, 0.4)
        XCTAssertLessThan(width, 0.6)
        var carpeted = first
        carpeted.floor = "carpet"
        let soft = await planner.build(carpeted, rows: 2, night: false)
        let carpet = try XCTUnwrap(soft)
        XCTAssertNil(OfficeFurniture.boards(carpet))

        let corner = SIMD2<Float>(built.bounds.x0, built.bounds.z0)
        for night in [false, true] {
            let lamps = night ? OfficeFurniture.lamps(built) : []
            let plain = try XCTUnwrap(OfficeLight.clay(night: night, lamps: lamps).shaderModifiers)
            XCTAssertEqual(Array(plain.keys), [.fragment])
            let room = OfficeLight.clay(night: night, lamps: lamps, room: true, corner: corner, boards: width)
            let detailed = try XCTUnwrap(room.shaderModifiers)
            let surface = try XCTUnwrap(detailed[.surface]), fragment = try XCTUnwrap(detailed[.fragment])
            let unchanged = try XCTUnwrap(plain[.fragment])
            XCTAssertTrue(fragment.hasPrefix(unchanged), "the light stays as it was")
            for source in [unchanged, surface, fragment] {
                for wrong in ["nan", "inf", "e-0", "Optional"] { XCTAssertFalse(source.contains(wrong), wrong) }
            }
            for helper in ["officeHash", "officeNoise", "officeHeight"] {
                let declared = try XCTUnwrap(surface.range(of: "float \(helper)(float2"), helper)
                let body = try XCTUnwrap(surface.range(of: "#pragma body"))
                XCTAssertLessThan(declared.lowerBound, body.lowerBound, helper)
                XCTAssertTrue(surface[body.upperBound...].contains("\(helper)("), helper)
            }
            XCTAssertTrue(surface.contains("_surface.normal = "), "the relief is lit")
            XCTAssertFalse(fragment.contains("officeNoise"), "the glint needs no helper")
        }
    }

    func test_theClayOfOutdoorPropsChangesNoOther() throws {
        let corner = SIMD2<Float>(-3, -2)
        for night in [false, true] {
            let plain = try XCTUnwrap(OfficeLight.clay(night: night).shaderModifiers)
            let off = try XCTUnwrap(OfficeLight.clay(night: night, props: false, ground: 0.17).shaderModifiers)
            XCTAssertEqual(Array(off.keys), [.fragment])
            XCTAssertEqual(off[.fragment], plain[.fragment])
            let room = try XCTUnwrap(OfficeLight.clay(night: night, room: true, corner: corner, boards: 0.5).shaderModifiers)
            let both = try XCTUnwrap(OfficeLight.clay(night: night, room: true, corner: corner, boards: 0.5, props: true, ground: 0.17).shaderModifiers)
            XCTAssertEqual(Set(both.keys), Set(room.keys))
            XCTAssertEqual(both[.surface], room[.surface])
            XCTAssertEqual(both[.fragment], room[.fragment])

            let props = try XCTUnwrap(OfficeLight.clay(night: night, props: true, ground: 0.17).shaderModifiers)
            let surface = try XCTUnwrap(props[.surface])
            let fragment = try XCTUnwrap(props[.fragment])
            XCTAssertTrue(fragment.hasPrefix(try XCTUnwrap(plain[.fragment])), "the light stays as it was")
            for source in [surface, fragment] {
                for wrong in ["nan", "inf", "e-0", "Optional"] { XCTAssertFalse(source.contains(wrong), wrong) }
            }
            let body = try XCTUnwrap(surface.range(of: "#pragma body"))
            for helper in ["officeHash", "officeNoise", "officeHeight"] {
                let declared = try XCTUnwrap(surface.range(of: "float \(helper)(float2"), helper)
                XCTAssertLessThan(declared.lowerBound, body.lowerBound, helper)
                // The hash is called by the noise alone.
                if helper != "officeHash" { XCTAssertTrue(surface[body.upperBound...].contains("\(helper)("), helper) }
            }
            XCTAssertTrue(surface.contains("_surface.normal = "), "the relief is lit")
            XCTAssertTrue(surface[..<body.lowerBound].contains("officeHash(officeCell)"))
        }
    }

    func test_anUnknownChoiceIsLeftOutAndTheCharacterStillAppears() async throws {
        let plain = try XCTUnwrap(CharacterWorkshop.shared.model(AgentLook(), light: true))
        // The second is a name every object of the script has.
        for unknown in ["comet", "constructor"] {
            for key in ["body", "color", "outfit", "skin", "hair", "hat", "glasses", "face", "wear", "mark", "build"] {
                let look = try JSONDecoder().decode(AgentLook.self, from: Data(#"{"\#(key)":"\#(unknown)"}"#.utf8))
                let model = CharacterWorkshop.shared.model(look, light: true)
                XCTAssertEqual(model?.bones.count, plain.bones.count, "\(key): \(unknown)")
            }
        }
    }

    /// The main thread asks `ready` while other characters are being built, and must not wait for them.
    func test_aFinishedCharacterCanBeHadWhileOthersAreBuilt() async throws {
        let known = AgentLook()
        XCTAssertNotNil(CharacterWorkshop.shared.model(known, light: true))
        let others = ["#123456", "#234567", "#345678", "#456789"].map { color in
            var look = known
            look.color = color
            return look
        }
        try await withThrowingTaskGroup(of: Bool.self) { group in
            for look in others { group.addTask { await CharacterWorkshop.shared.made(look, light: true) != nil } }
            for _ in 0..<50 {
                XCTAssertNotNil(CharacterWorkshop.shared.ready(known, light: true))
                try await Task.sleep(for: .milliseconds(1))
            }
            for try await isMade in group { XCTAssertTrue(isMade) }
        }
    }

    func test_aBrokenRoomIsTheFirstOne() async throws {
        let first = await OfficePlanner.shared.first
        for broken in ["null", "[]", "3", #"{"style":"castle","things":"many"}"#, #"{"style":"constructor"}"#] {
            let plan = await OfficePlanner.shared.read(Data(broken.utf8))
            XCTAssertEqual(plan, first, broken)
        }
    }

    // MARK: Pictures for a reviewer, when `HERON_PROOF_DIR` names a folder

    func test_renderTheCharacters() async throws {
        guard let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty else { throw XCTSkip("HERON_PROOF_DIR is not set") }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func save(_ look: AgentLook, _ mood: AvatarMood, _ framing: AvatarFraming, _ name: String) throws {
            let picture = try XCTUnwrap(AvatarPicture.image(look: look, mood: mood, framing: framing, pixels: 512))
            let url = dir.appendingPathComponent(name + ".png") as CFURL
            let file = try XCTUnwrap(CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(file, picture, nil)
            XCTAssertTrue(CGImageDestinationFinalize(file))
        }
        for mood in AvatarMood.allCases {
            try save(AgentLook(), mood, .portrait, "heron-\(mood.rawValue)")
            try save(AgentLook(), mood, .full, "heron-\(mood.rawValue)-full")
        }
        try save(AgentLook(), .speaking, .call, "heron-call")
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
