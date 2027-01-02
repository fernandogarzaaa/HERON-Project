import XCTest
import SceneKit
import simd
@testable import HeronAvatar

@MainActor
final class CompanionTests: XCTestCase {
    private func plain(_ body: CompanionBody) -> AgentLook {
        var look = AgentLook()
        look.body = body.rawValue
        let palette = AgentLook.colors
        look.color = body == .heron ? "slate" : palette.first { OfficeColor.named($0) == body.traits?.natural[.coat] } ?? "clay"
        look.outfit = palette.first { OfficeColor.named($0) == body.traits?.natural[.outfit] } ?? "cream"
        look.skin = "s4"
        look.hair = "bun"
        look.wear = "none"
        return look
    }

    private func meshes(_ root: SCNNode) -> [SCNNode] {
        root.childNodes { node, _ in node.geometry != nil }
    }

    private func joint(_ skin: SCNSkinner, _ name: String) throws -> SCNNode {
        try XCTUnwrap(skin.bones.first { $0.name == name })
    }

    func testEachActorOwnsItsSkeletonAndPaintAndOnlyOneBodyIsVisible() async throws {
        for body in CompanionBody.allCases {
            XCTAssertNotNil(body.url)
            let natural = plain(body)
            var custom = natural
            custom.color = "#178F6A"
            custom.outfit = natural.outfit == "rose" ? "sky" : "rose"
            custom.skin = "s1"
            let still = AvatarCharacter(look: natural, light: true, now: true)
            let live = AvatarCharacter(look: custom, light: false, now: true)
            // The person's hair is a second piece. Everyone else is one.
            XCTAssertEqual(meshes(still.node).count, body == .person ? 2 : 1)
            XCTAssertEqual(meshes(live.node).count, body == .person ? 2 : 1)
            let first = try XCTUnwrap(meshes(still.node).first { $0.skinner != nil })
            let second = try XCTUnwrap(meshes(live.node).first { $0.skinner != nil })
            let a = try XCTUnwrap(first.skinner), b = try XCTUnwrap(second.skinner)
            XCTAssertTrue(Set(a.bones.map(ObjectIdentifier.init)).isDisjoint(with: b.bones.map(ObjectIdentifier.init)))
            let colors = try XCTUnwrap(first.geometry?.materials)
            let dyes = try XCTUnwrap(second.geometry?.materials)
            XCTAssertTrue(Set(colors.map(ObjectIdentifier.init)).isDisjoint(with: dyes.map(ObjectIdentifier.init)))
            XCTAssertTrue(meshes(live.node).flatMap { $0.geometry?.materials ?? [] }.contains { body.colorRole($0.name ?? "") == .coat })
            for paint in dyes {
                let name = try XCTUnwrap(paint.name)
                XCTAssertEqual(paint.shaderModifiers?[.surface] != nil, body.colorRole(name) != nil, name)
            }
            let quiet = try joint(a, "jaw")
            let mouth = try joint(b, "jaw")
            let y = quiet.simdPosition.y
            live.move(.talk, seated: false, time: 1, dt: 1, still: true, mouth: AvatarMouth(open: 1))
            XCTAssertEqual(mouth.simdPosition.y - y, body.binding.jawLocalY, accuracy: 0.0002)
            XCTAssertEqual(quiet.simdPosition.y, y, accuracy: 0.00001)
            live.move(.sleep, seated: false, time: 2, dt: 1, still: true, mouth: .closed)
            XCTAssertEqual(mouth.simdPosition.y, y, accuracy: 0.0002)
            for side in ["L", "R"] {
                let lid = try joint(b, "lidUpper" + side)
                let awake = try joint(a, "lidUpper" + side)
                XCTAssertEqual(lid.simdOrientation.angle, body.binding.upperPitch, accuracy: 0.002)
                XCTAssertLessThan(awake.simdOrientation.angle, 0.002)
            }
        }
    }

    func testSavedChoicesHaveTheirOwnGeometryAndSurviveAChangeOfMotion() async throws {
        let choices: [(WritableKeyPath<AgentLook, String>, [String])] = [
            (\.hat, AgentLook.hats), (\.glasses, AgentLook.glassesKinds),
            (\.face, AgentLook.faces), (\.wear, AgentLook.wears), (\.mark, AgentLook.marks)
        ]
        for body in CompanionBody.allCases {
            for (field, values) in choices {
                for name in values where name != "none" {
                    var look = plain(body)
                    look[keyPath: field] = name
                    let actor = AvatarCharacter(look: look, light: true, now: true)
                    let models = meshes(actor.node)
                    XCTAssertEqual(models.filter { $0.skinner != nil }.count, 1, "\(body) \(name)")
                    if name == body.sculptedGlasses {
                        XCTAssertTrue(models.contains { $0.geometry?.materials.contains { $0.name == "BurnishedBrass" } == true }, "\(body) \(name)")
                    } else {
                        XCTAssertTrue(models.contains { $0.skinner == nil && ($0.geometry?.elementCount ?? 0) > 0 },
                                      "\(body) \(name) did not load")
                    }
                    actor.move(.think, seated: false, time: 1, dt: 1, still: true)
                    XCTAssertEqual(actor.look, look)
                    for node in models {
                        let center = node.simdConvertPosition(.zero, to: actor.node)
                        XCTAssertTrue(center.x.isFinite && center.y.isFinite && center.z.isFinite)
                    }
                }
            }
        }
    }

    func testPortraitAndOfficeKeepTheSameSavedLookAndLakeEvents() async throws {
        for body in CompanionBody.allCases {
            var look = plain(body)
            look.hat = "cowboy"
            look.glasses = "monocle"
            look.wear = "bowtie"
            look.mark = "star"
            look.build = "round"
            let loaded = await CompanionLibrary.made(look, light: true)
            let model = try XCTUnwrap(loaded)
            let portrait = AvatarStage(look: look, mood: .speaking, framing: .portrait, light: true, now: true, model: model)
            portrait.step(1, still: true)
            let office = AvatarCharacter(look: look, light: true, film: false, now: true)
            let faces = meshes(portrait.scene.rootNode), seated = meshes(office.node)
            XCTAssertGreaterThanOrEqual(faces.count, body.sculptedGlasses == "monocle" ? 4 : 5)
            XCTAssertEqual(faces.count, seated.count)
            XCTAssertEqual(faces.filter { $0.skinner != nil }.count, 1)
            XCTAssertEqual(seated.filter { $0.skinner != nil }.count, 1)
            XCTAssertGreaterThan(model.stretch.x, model.stretch.y)
            var moments = [AvatarCharacter.Moment]()
            office.onMoment = { moments.append($0) }
            office.react(.plunge)
            for _ in 0..<108 { office.step(1 / 30) }
            XCTAssertEqual(moments, [.splash, .rise])
            XCTAssertEqual(office.look, look)
        }
    }

    func testInvalidRigsAndUnknownBodiesAreRejected() async throws {
        var look = AgentLook()
        look.body = "unicorn"
        XCTAssertNil(CompanionBody(look: look))
        let statue = SCNNode()
        statue.addChildNode(SCNNode(geometry: SCNBox(width: 1, height: 1, length: 1, chamferRadius: 0)))
        XCTAssertNil(CompanionSkin(template: statue, pivots: CompanionBody.heron.binding.pivots))
        for body in CompanionBody.allCases {
            for role in ["Face", "FaceNap", "FaceChestnut", "FinchChestnut", "Beak", "Feet", "Lash", "VelvetLash", "BurnishedBrass", "Patch", "Screen"] {
                XCTAssertNil(body.colorRole(role))
            }
        }
    }

    func testSavedDyesPreserveTheNaturalPaletteAndRespectCustomSwatches() async throws {
        for body in CompanionBody.allCases {
            var look = plain(body)
            XCTAssertNil(body.dye(.coat, look: look))
            XCTAssertNil(body.dye(.outfit, look: look))
            look.color = "#1746AB"
            look.outfit = "#B0305A"
            let fur = try XCTUnwrap(body.dye(.coat, look: look))
            let knit = try XCTUnwrap(body.dye(.outfit, look: look))
            XCTAssertEqual(SIMD3(fur.x, fur.y, fur.z), OfficeColor(0x1746AB).rgb)
            XCTAssertEqual(SIMD3(knit.x, knit.y, knit.z), OfficeColor(0xB0305A).rgb)
            XCTAssertGreaterThan(fur.w, 0)
            XCTAssertGreaterThan(knit.w, 0)
            for item in CompanionAccessory.allCases {
                XCTAssertNil(item.colorRole("Gold"))
                XCTAssertNil(item.colorRole("Leather"))
                XCTAssertEqual(item.colorRole("OutfitNap"), .outfit)
            }
            look.hat = "scarf"
            look.glasses = "cowboy"
            look.wear = "monocle"
            XCTAssertTrue(CompanionAccessory.selected(by: look).isEmpty)
        }
    }

    func testEveryCharacterHasItsOwnSculptureAndNoneOfItsCostumeIsStuckOn() throws {
        XCTAssertEqual(Set(CompanionBody.allCases.map(\.rawValue)), Set(AgentLook.bodies))
        for body in CompanionBody.allCases {
            var look = plain(body)
            XCTAssertEqual(CompanionBody(look: look), body)
            guard let own = body.sculptedGlasses else {
                XCTAssertNil(body.hiddenMaterial(look))
                continue
            }
            for glasses in AgentLook.glassesKinds {
                look.glasses = glasses
                let actor = AvatarCharacter(look: look, light: true, now: true)
                let brass = meshes(actor.node).filter { $0.skinner != nil }.flatMap { $0.geometry?.materials ?? [] }.filter { $0.name == "BurnishedBrass" }
                XCTAssertEqual(brass.count, glasses == own ? 1 : 0, "\(body) \(glasses)")
            }
        }
    }

    func testEveryHairstyleIsSculptedDyedAndFollowsTheHead() throws {
        for body in CompanionBody.allCases where body != .person { XCTAssertNil(body.hairURL(plain(body))) }
        var shapes = Set<URL>()
        for style in AgentLook.hairs {
            var look = plain(.person)
            (look.hair, look.color) = (style, "#1746AB")
            shapes.insert(try XCTUnwrap(CompanionBody.person.hairURL(look), style))
            let actor = AvatarCharacter(look: look, light: true, now: true)
            let skin = try XCTUnwrap(meshes(actor.node).compactMap(\.skinner).first, style)
            let hair = meshes(try joint(skin, "head")).flatMap { $0.geometry?.materials ?? [] }.filter { $0.name?.hasPrefix("Coat") == true }
            XCTAssertEqual(hair.count, 1, style)
            XCTAssertNotNil(hair.first?.shaderModifiers?[.surface], style)
            look.hat = "beanie"
            XCTAssertEqual(CompanionBody.person.hair(look), ["long", "bald"].contains(style) ? style : "short")
        }
        XCTAssertEqual(shapes.count, AgentLook.hairs.count)
        var old = plain(.person)
        old.hair = "mohawk"
        XCTAssertEqual(CompanionBody.person.hair(old), "short")
    }

    func testBorrowedPiecesSitOnTheHeadAndCollarOfWhoeverWearsThem() throws {
        for body in CompanionBody.allCases {
            for piece in CompanionAccessory.allCases where !body.ownsArt(piece) {
                guard let url = body.url(for: piece) else { continue }
                let scene = try SCNScene(url: url, options: [.convertToYUp: true])
                let box = scene.rootNode.boundingBox, place = body.placement(piece)
                let middle = place * SIMD4<Float>(Float(box.min.x + box.max.x) / 2, Float(box.min.y + box.max.y) / 2, Float(box.min.z + box.max.z) / 2, 1)
                let goal = piece == .cowboy ? body.binding.hat : piece == .monocle ? body.fit.lensL : body.binding.collar
                XCTAssertLessThan(abs(middle.x - goal.x), 0.09, "\(body) \(piece)")
                XCTAssertLessThan(abs(middle.y - goal.y), 0.16, "\(body) \(piece)")
            }
        }
    }

    func testPreviouslyShownLooksCanSwitchBodiesAndRestoreGear() async throws {
        let first = plain(.bear)
        var second = plain(.heron)
        second.hat = "cowboy"
        second.wear = "scarf"
        second.glasses = "monocle"
        let actor = AvatarCharacter(look: first, now: true)
        let loaded = await CompanionLibrary.made(second, light: true)
        XCTAssertNotNil(loaded)
        actor.look = second
        let model = try XCTUnwrap(meshes(actor.node).compactMap(\.skinner).first)
        XCTAssertFalse(model.bones.filter { $0.name == "wingL" }.isEmpty)
        let chosen = CompanionAccessory.selected(by: second)
        XCTAssertEqual(chosen, [.cowboy, .monocle, .scarf])
        for item in chosen where CompanionBody.heron.url(for: item) != nil {
            let mount = try joint(model, item.joint)
            XCTAssertFalse(meshes(mount).isEmpty, "\(item) lost its mount")
        }
        XCTAssertGreaterThan(meshes(actor.node).count, 1)
        actor.look = first
        let restored = try XCTUnwrap(meshes(actor.node).first?.skinner)
        XCTAssertEqual(meshes(actor.node).count, 1)
        XCTAssertFalse(restored.bones.contains { $0.name == "wingL" })
        XCTAssertEqual(actor.look, first)
    }

    private func assertEqual(_ actual: simd_float4x4, _ expected: simd_float4x4,
                             file: StaticString = #filePath, line: UInt = #line) {
        for index in 0..<4 {
            XCTAssertLessThan(simd_distance(actual[index], expected[index]), 0.00001, file: file, line: line)
        }
    }

    func testRestDeltasAndCombinedJawAndBlinkRemainLocalToEachActor() async throws {
        for body in CompanionBody.allCases {
            var pose = CompanionPose()
            for name in body.binding.pivots.keys {
                assertEqual(pose.delta(for: name, body: body), matrix_identity_float4x4)
            }
            pose.blink = 1
            pose.mouth = 1
            pose.head = simd_quatf(angle: 1.2, axis: [0, 1, 0])
            let jaw = pose.delta(for: "jaw", body: body)
            XCTAssertEqual(jaw.columns.3.y, body.binding.jawLocalY, accuracy: 0.00001)
            XCTAssertEqual(simd_quatf(jaw).angle, 0.068, accuracy: 0.00001)
            let turn = simd_quatf(pose.delta(for: "head", body: body))
            XCTAssertEqual(turn.angle, 0.31, accuracy: 0.00001)
            for side in ["L", "R"] {
                let upper = pose.delta(for: "lidUpper" + side, body: body)
                let lower = pose.delta(for: "lidLower" + side, body: body)
                XCTAssertEqual(upper.columns.1.z, sin(body.binding.upperPitch), accuracy: 0.00001)
                XCTAssertEqual(lower.columns.1.z, sin(body.binding.lowerPitch), accuracy: 0.00001)
            }
            pose.head = simd_quatf(ix: 0, iy: 0, iz: 0, r: 0)
            pose.mouth = .nan
            assertEqual(pose.delta(for: "head", body: body), matrix_identity_float4x4)
            assertEqual(pose.delta(for: "jaw", body: body), matrix_identity_float4x4)
        }
    }

    func testMirroredJointOrderMatchesTheAuthoredGesture() async throws {
        var pose = CompanionPose()
        pose.right.raise = 1
        pose.right.reach = -1
        pose.right.twist = 1
        pose.left = pose.right
        for side in ["L", "R"] {
            let sign: Float = side == "L" ? -1 : 1
            let spread = simd_quatf(angle: sign * 0.114, axis: [0, 0, 1])
            let fan = simd_quatf(angle: sign * 0.045, axis: [0, 1, 0])
            assertEqual(pose.delta(for: "wing" + side, body: .heron), simd_float4x4(spread * fan))
            let reach = simd_quatf(angle: -0.160, axis: [1, 0, 0])
            let twist = simd_quatf(angle: 0.041, axis: [0, 1, 0])
            let raise = simd_quatf(angle: sign * 0.120, axis: [0, 0, 1])
            assertEqual(pose.delta(for: "arm" + side, body: .bear), simd_float4x4(twist * reach * raise))
        }
    }

    func testABookIsInFrontOfTheChestAndLongArmsComeForwardToHoldIt() async throws {
        for body in CompanionBody.allCases {
            let hold = body.bookHold
            XCTAssertGreaterThan(hold.place.z, body.binding.chest.z + 0.05, "\(body)")
            XCTAssertLessThan(hold.place.y, body.binding.chest.y, "\(body)")
            var pose = CompanionPose()
            pose.hold = 1
            for side in ["L", "R"] {
                // A hand hangs below its shoulder.
                let hand = pose.delta(for: "arm" + side, body: body) * SIMD4<Float>(0, -0.27, 0, 1)
                guard body.freeLimbs else {
                    XCTAssertEqual(hand.z, 0, accuracy: 0.001, "\(body)")
                    continue
                }
                XCTAssertGreaterThan(hand.z, 0.07, "\(body)")
                XCTAssertGreaterThan(side == "L" ? hand.x : -hand.x, 0, "\(body) \(side) comes in to the book")
            }
        }
    }

    func testMeasuredCollarAndChestAnchorsAndFullWeightTuckBound() async throws {
        for body in CompanionBody.allCases {
            for point in [body.binding.collar, body.binding.chest] {
                let surface = body.fit.front(at: [point.x, point.y])
                XCTAssertEqual(surface, point.z, accuracy: 0.010)
            }
            XCTAssertGreaterThan(body.fit.lensRadius, 0)
            XCTAssertGreaterThan(body.fit.hatRadii.x, 0)
            XCTAssertGreaterThan(body.fit.collarRadii.y, 0)
        }
        var pose = CompanionPose()
        pose.tuckBrim = true
        let rig = CompanionBody.heron.binding
        let fold = pose.delta(for: "brim", body: .heron)
        let bottom = rig.brim.y + (fold * SIMD4<Float>(0, -rig.brim.y, 0, 1)).y
        XCTAssertGreaterThan(bottom, rig.eyeL.y + 0.04715 * 1.25)
    }

    func testFallbackGogglesKeepBothEyeOpeningsClear() async throws {
        for body in CompanionBody.allCases {
            var look = plain(body)
            look.glasses = "goggles"
            for light in [false, true] {
                let model = try XCTUnwrap(CompanionLibrary.now(look, light: light))
                let style = try XCTUnwrap(model.style)
                let frame = try XCTUnwrap(model.parts.first { $0.bone == "head" && $0.material == "cloth" })
                let lenses = try XCTUnwrap(model.parts.first { $0.bone == "head" && $0.material == "glass" })
                let strap = frame.places.map { $0 / style.height + body.binding.head }
                let glass = lenses.places.map { $0 / style.height + body.binding.head }
                XCTAssertTrue(strap.contains { $0.z < body.binding.head.z })
                let fit = body.fit
                for (center, eye) in [(fit.lensL, body.binding.eyeL), (fit.lensR, body.binding.eyeR)] {
                    let blocked = strap.contains { point in
                        let offset = SIMD2(point.x - center.x, point.y - center.y)
                        return point.z > eye.z && simd_length(offset) < fit.lensRadius * 0.80
                    }
                    let near = strap.filter { $0.z > eye.z }.min { simd_distance(SIMD2($0.x, $0.y), SIMD2(center.x, center.y)) < simd_distance(SIMD2($1.x, $1.y), SIMD2(center.x, center.y)) }
                    XCTAssertFalse(blocked, "\(body) strap crosses eye at \(center): \(String(describing: near))")
                    XCTAssertTrue(glass.contains { simd_distance($0, center) < 0.014 })
                }
            }
        }
    }

    func testHeronsTieTakesTheOutfitColorBecauseNothingElseShowsIt() throws {
        var look = AgentLook()
        (look.body, look.wear, look.outfit) = ("heron", "tie", "lagoon")
        let dye = try XCTUnwrap(CompanionBody.heron.dye(.outfit, look: look, accessory: .tie))
        XCTAssertEqual(SIMD3(dye.x, dye.y, dye.z), OfficeColor.named("lagoon").rgb)
        XCTAssertNil(CompanionBody.bear.dye(.outfit, look: look, accessory: .tie), "the bear's own knitwear shows it")
        XCTAssertNotNil(CompanionBody.robot.dye(.outfit, look: look, accessory: .scarf))
    }

    func testASculptureStaysWhileSomeoneWearsItAndGoesAfterwards() throws {
        let look = plain(.fox)
        try autoreleasepool {
            CompanionLibrary.tidy(unusedFor: .zero)
            let others = CompanionLibrary.kept
            let actor = AvatarCharacter(look: look, now: true)
            XCTAssertGreaterThan(CompanionLibrary.kept, others)
            CompanionLibrary.tidy(unusedFor: .zero)
            XCTAssertGreaterThan(CompanionLibrary.kept, others, "someone wears it")
            XCTAssertNotNil(try XCTUnwrap(meshes(actor.node).first { $0.skinner != nil }).geometry)
        }
        let before = CompanionLibrary.kept
        CompanionLibrary.tidy()
        XCTAssertEqual(CompanionLibrary.kept, before, "it was used just now")
        CompanionLibrary.tidy(unusedFor: .zero)
        XCTAssertLessThan(CompanionLibrary.kept, before, "nobody wears it any more")
        let next = AvatarCharacter(look: look, now: true)
        XCTAssertNotNil(meshes(next.node).first { $0.skinner != nil }, "it is read again when somebody needs it")
    }

    func testLegacyMaterialSlotsMatchTheImportedAssetAndProtectTheFace() async throws {
        for body in CompanionBody.allCases {
            let actor = AvatarCharacter(look: plain(body), now: true)
            let skin = try XCTUnwrap(meshes(actor.node).first { $0.skinner != nil })
            let names = try XCTUnwrap(skin.geometry?.materials.map { $0.name ?? "" })
            XCTAssertEqual(names, body.materialNames.filter { $0 != body.hiddenMaterial(plain(body)) })
            let slots = body.materialNames
            for (index, name) in slots.enumerated() {
                XCTAssertEqual(body.colorRole(at: index, count: slots.count), body.colorRole(name))
                XCTAssertNil(body.colorRole(at: index, count: slots.count + 1))
            }
            XCTAssertNil(body.colorRole(at: -1, count: slots.count))
            XCTAssertNil(body.colorRole(at: slots.count, count: slots.count))
            for accessory in CompanionAccessory.allCases {
                guard let asset = body.url(for: accessory) else { continue }
                let scene = try SCNScene(url: asset, options: [.convertToYUp: true])
                let slots = meshes(scene.rootNode).flatMap { node in
                    (node.geometry?.materials ?? []).map { $0.name ?? "" }
                }
                XCTAssertFalse(slots.isEmpty)
                if body.ownsArt(accessory), body.traits != nil {
                    XCTAssertEqual(slots, ["Silk"], "\(body) \(accessory)")
                    var look = plain(body)
                    look.outfit = "rose"
                    XCTAssertNil(body.dye(.outfit, look: look, accessory: accessory), "its own clothes show the color, the silk stays as it is")
                    continue
                }
                for (index, name) in slots.enumerated() {
                    let role = accessory.colorRole(at: index, count: slots.count)
                    XCTAssertEqual(role, accessory.colorRole(name), "\(body) \(accessory) \(name)")
                }
                XCTAssertNil(accessory.colorRole(at: -1, count: slots.count))
                XCTAssertNil(accessory.colorRole(at: slots.count, count: slots.count))
                XCTAssertNil(accessory.colorRole(at: 0, count: 99))
            }
        }
    }

    func testThePackedMacAppUsesItsOwnSculpturesAndNeverAsksForAPackageBundle() throws {
        let app = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).app")
        defer { try? FileManager.default.removeItem(at: app) }
        let folder = app.appending(path: "Contents/Resources/Companions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: folder.appending(path: "Fox.usdz"))
        var asked = false
        let packed = CompanionBody.home(of: try XCTUnwrap(Bundle(url: app))) {
            asked = true
            return .main
        }
        XCTAssertFalse(asked)
        XCTAssertNotNil(packed.url(forResource: "Fox", withExtension: "usdz", subdirectory: "Companions"))
        _ = CompanionBody.home(of: .main) {
            asked = true
            return .main
        }
        XCTAssertTrue(asked, "tests and the iPhone app use the package's own files")
    }
}
