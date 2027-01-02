#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import HeronAvatar
import RealityKit
import simd
import XCTest
@testable import HeronVisit

final class VisitCompanionTests: XCTestCase {
    private func wardrobe(_ body: CompanionBody) -> StageWardrobe {
        var look = AgentLook()
        look.body = body.rawValue
        look.color = body == .bear ? "clay" : "slate"
        look.hair = "bun"
        look.wear = "none"
        look.outfit = "cream"
        return StageWardrobe(look: look)
    }

    @MainActor
    private func joint(_ name: String, in actor: Entity) throws -> simd_float4x4 {
        let driver = try XCTUnwrap(actor.findEntity(named: "Performance") as? ModelEntity)
        let index = try XCTUnwrap(driver.jointNames.firstIndex { $0.split(separator: "/").last == Substring(name) })
        return driver.jointTransforms[index].matrix
    }

    private func difference(_ a: simd_float4x4, _ b: simd_float4x4) -> Float {
        (0..<4).map { simd_distance(a[$0], b[$0]) }.max() ?? .infinity
    }

    @MainActor
    func testSavedBuildSurvivesBreathingTravelAndReducedMotion() throws {
        let builds: [(String, SIMD3<Float>)] = [
            ("small", [0.86, 0.84, 0.86]), ("tall", [0.96, 1.13, 0.96]), ("round", [1.15, 0.97, 1.13])
        ]
        for body in ["bear", "fox"] {
            let acting = VisitActing()
            let world = Entity()
            for (build, proportions) in builds {
                var saved = wardrobe(.bear)
                saved.look.body = body
                saved.look.build = build
                let figure = acting.makeFigure(saved)
                world.addChild(figure)
                let shadow = try XCTUnwrap(figure.findEntity(named: "contact-shadow"))
                XCTAssertLessThan(simd_distance(figure.scale, proportions), 0.0001, build)
                acting.reduceMotion(false)
                acting.place(figure, in: VisitPlace(kind: .office, id: "lakeside"))
                for _ in 0..<8 { acting.tick(dt: 1 / 60) }
                XCTAssertGreaterThan(figure.scale.y, proportions.y)
                XCTAssertEqual(figure.scale.x * figure.scale.y, proportions.x * proportions.y, accuracy: 0.0001)
                XCTAssertEqual(shadow.position(relativeTo: world).y, 0.034, accuracy: 0.0002)
                acting.place(figure, in: VisitPlace(kind: .outdoor, id: "terrace"))
                acting.reduceMotion(true)
                acting.tick(dt: 1 / 60)
                XCTAssertLessThan(simd_distance(figure.scale, proportions), 0.0001, build)
                XCTAssertEqual(shadow.position(relativeTo: world).y, 0.004, accuracy: 0.0002)
            }
        }
    }

    @MainActor
    func testFacialDetailsTurnWithTheHeadWhileBadgesStayOnTheChest() throws {
        let faces = ["freckles", "blush", "moustache", "beard"]
        let marks = ["star", "heart", "bolt", "moon", "leaf"]
        for (index, body) in AgentLook.bodies.enumerated() {
            let acting = VisitActing()
            var saved = wardrobe(.heron)
            saved.look.body = body
            saved.look.face = faces[index % faces.count]
            saved.look.mark = marks[index % marks.count]
            saved.look.wear = index.isMultiple(of: 2) ? "tie" : "bowtie"
            let root = acting.makeFigure(saved)
            acting.bind(root)
            let face = try XCTUnwrap(root.findEntity(named: "face:" + saved.look.face), body)
            let badge = try XCTUnwrap(root.findEntity(named: "mark:" + saved.look.mark), body)
            let cheeks = face.visualBounds(relativeTo: root)
            let pin = badge.visualBounds(relativeTo: root)
            XCTAssertGreaterThan(cheeks.extents.x, 0.08, body)
            XCTAssertGreaterThan(pin.extents.x, 0.02, body)
            XCTAssertGreaterThan(pin.center.z, 0.07, body)
            XCTAssertGreaterThan(cheeks.center.y, pin.center.y + 0.08, body)
            let before = face.transformMatrix(relativeTo: root)
            let fixed = badge.transformMatrix(relativeTo: root)
            acting.lookToward([1, 0.35])
            acting.tick(dt: 0.05)
            XCTAssertGreaterThan(difference(before, face.transformMatrix(relativeTo: root)), 0.01, body)
            XCTAssertLessThan(difference(fixed, badge.transformMatrix(relativeTo: root)), 0.0001, body)
        }
    }

    @MainActor
    func testPersonKeepsIndependentHairShirtAndSkinColours() throws {
        let skins: [UInt32] = [0xF6D7C0, 0xE6B48F, 0xC68B62, 0x96613F, 0x5F3B28]
        for hair in AgentLook.hairs {
            for (i, skin) in skins.enumerated() {
                var saved = wardrobe(.person)
                saved.look.hair = hair
                saved.look.color = "#412D22"
                saved.look.outfit = "#128A93"
                saved.look.skin = "s" + String(i + 1)
                func colour(_ role: CompanionColorRole) -> SIMD3<Float>? {
                    CompanionBody.person.dye(role, look: saved.look).map { SIMD3($0.x, $0.y, $0.z) }
                }
                XCTAssertEqual(colour(.coat), OfficeColor(0x412D22).rgb)
                XCTAssertEqual(colour(.outfit), OfficeColor(0x128A93).rgb)
                // The fourth tone is the one the figure was sculpted in.
                XCTAssertEqual(colour(.skin), i == 3 ? nil : OfficeColor(skin).rgb)
                guard i == 0 else { continue }
                let actor = try XCTUnwrap(VisitCompanion(saved))
                let head = try XCTUnwrap(actor.root.findEntity(named: "companion-head"))
                XCTAssertNotNil(head.findEntity(named: "hair:" + hair), hair)
            }
        }
    }

    @MainActor
    func testEyeReflectionsFollowTheSkullAndHideDuringBlinks() throws {
        for body in CompanionBody.allCases {
            let actor = try XCTUnwrap(VisitCompanion(wardrobe(body)))
            let head = try XCTUnwrap(actor.root.findEntity(named: "companion-head"))
            let group = try XCTUnwrap(head.findEntity(named: "eye-reflections"))
            XCTAssertEqual(group.children.count, body == .robot ? 0 : 2)
            XCTAssertTrue(group.isEnabled)
            let eyes = [body.binding.eyeL, body.binding.eyeR]
            var pose = CompanionPose()
            pose.head = simd_quatf(angle: 0.21, axis: [0, 1, 0])
            actor.apply(pose)
            for (spot, eye) in zip(group.children, eyes) {
                let offset = spot.position(relativeTo: head) + body.binding.head - eye
                XCTAssertGreaterThan(offset.z, body.visit.eyeRadius * 0.85)
                XCTAssertLessThan(simd_length(offset), body.visit.eyeRadius * 1.05)
                XCTAssertGreaterThan(offset.y, 0)
            }
            pose.blink = 1
            actor.apply(pose)
            XCTAssertFalse(group.isEnabled)
            let closed = try joint("lidUpperL", in: actor.root)
            pose.alertness = 1
            actor.apply(pose)
            XCTAssertLessThan(try difference(closed, joint("lidUpperL", in: actor.root)), 0.0001)
            actor.reset()
            XCTAssertTrue(group.isEnabled)
        }
    }

    @MainActor
    func testSpeakingOnOneStageAndFreezingItDoesNotChangeAnother() async throws {
        for body in CompanionBody.allCases {
            let a = VisitActing()
            let b = VisitActing()
            let source = a.makeFigure(wardrobe(body))
            let other = b.makeFigure(wardrobe(body))
            source.position = [0.02, 0.10, 1.28]
            a.bind(source)
            b.bind(other)
            let jaw = try joint("jaw", in: source)
            let head = try joint("head", in: source)
            let eye = try joint("eyeL", in: source)
            a.lookToward([1, 0.5])
            a.celebrate()
            a.lookCurious()
            for _ in 0..<9 {
                a.tick(dt: 1 / 60, voice: 0.92)
                b.tick(dt: 1 / 60, voice: 0)
            }
            XCTAssertGreaterThan(try difference(jaw, joint("jaw", in: source)), 0.01)
            XCTAssertGreaterThan(try difference(head, joint("head", in: source)), 0.05)
            XCTAssertGreaterThan(try difference(eye, joint("eyeL", in: source)), 0.02)
            XCTAssertLessThan(try difference(jaw, joint("jaw", in: other)), 0.0001)
            XCTAssertGreaterThan(source.position.y, 0.10)
            a.reduceMotion(true)
            a.tick(dt: 0.05, voice: 1)
            XCTAssertEqual(source.position, [0.02, 0.10, 1.28])
            XCTAssertEqual(source.scale, [1, 1, 1])
            XCTAssertLessThan(try difference(jaw, joint("jaw", in: source)), 0.0001)
            XCTAssertLessThan(try difference(head, joint("head", in: source)), 0.0001)
            XCTAssertLessThan(try difference(eye, joint("eyeL", in: source)), 0.0001)
            a.reduceMotion(false)
            a.tick(dt: 1 / 60, voice: 1)
            XCTAssertGreaterThan(try difference(jaw, joint("jaw", in: source)), 0.01)
        }
    }

    @MainActor
    func testPickTargetsFollowAReplacedFigureAndLeaveTheDeskAlone() async throws {
        let action = VisitActing()
        let desk = RealityOffice.interactiveRoom(style: "lakeside", night: false)
        let original = action.makeFigure(wardrobe(.bear))
        action.bind(original)
        let bounds = try XCTUnwrap(original.components[CollisionComponent.self])
        XCTAssertFalse(bounds.shapes.isEmpty)
        XCTAssertTrue(action.isFigure(original))
        XCTAssertTrue(action.isFigure(original.findEntity(named: "Performance")))
        XCTAssertFalse(action.isFigure(nil))
        XCTAssertFalse(action.isFigure(desk))
        let new = action.makeFigure(wardrobe(.heron))
        action.bind(new)
        XCTAssertFalse(action.isFigure(original))
        XCTAssertTrue(action.isFigure(new))
        new.isEnabled = false
        XCTAssertFalse(action.isFigure(new))
    }

    @MainActor
    func testSynchronizedHatGlassesAndNeckwearUseDifferentAnchors() async throws {
        for body in CompanionBody.allCases {
            var w = wardrobe(body)
            w.look.hat = "cowboy"
            w.look.wear = "bowtie"
            // One of the team has its monocle sculpted on, so that one tries another pair.
            let glasses = body.sculptedGlasses == "monocle" ? "shades" : "monocle"
            w.look.glasses = glasses
            let actor = try XCTUnwrap(VisitCompanion(w))
            let root = actor.root
            let hat = try XCTUnwrap(root.findEntity(named: "hat:cowboy"))
            let monocle = try XCTUnwrap(root.findEntity(named: "glasses:" + glasses), body.rawValue)
            let knot = try XCTUnwrap(root.findEntity(named: "wear:bowtie"))
            let beforeHat = hat.transformMatrix(relativeTo: root)
            let beforeChain = monocle.transformMatrix(relativeTo: root)
            let beforeKnot = knot.transformMatrix(relativeTo: root)
            var pose = CompanionPose()
            pose.head = simd_quatf(angle: 0.18, axis: [0, 1, 0])
            pose.mouth = 1
            actor.apply(pose)
            XCTAssertGreaterThan(difference(beforeHat, hat.transformMatrix(relativeTo: root)), 0.08)
            let turned = monocle.transformMatrix(relativeTo: root)
            XCTAssertGreaterThan(difference(beforeChain, turned), 0.08)
            XCTAssertLessThan(difference(beforeKnot, knot.transformMatrix(relativeTo: root)), 0.0001)
            let turnedHat = hat.transformMatrix(relativeTo: root)
            pose.brim = 0.11
            actor.apply(pose)
            XCTAssertGreaterThan(difference(turnedHat, hat.transformMatrix(relativeTo: root)), 0.06)
            XCTAssertLessThan(difference(turned, monocle.transformMatrix(relativeTo: root)), 0.0001)
            actor.reset()
            XCTAssertLessThan(difference(beforeChain, monocle.transformMatrix(relativeTo: root)), 0.0001)
            XCTAssertLessThan(difference(beforeHat, hat.transformMatrix(relativeTo: root)), 0.0001)
        }
    }

    @MainActor
    func testFootContactsCoverTheNearFloorPartsOfBothImportedSoles() throws {
        for kind in CompanionBody.allCases {
            let actor = try XCTUnwrap(VisitCompanion(wardrobe(kind)))
            let shadow = try XCTUnwrap(actor.root.findEntity(named: "contact-shadow"))
            let pads = shadow.children.map { $0.visualBounds(relativeTo: actor.root) }
                .sorted { $0.center.x < $1.center.x }
            let soles: [(min: SIMD2<Float>, max: SIMD2<Float>)] = kind == .bear
                ? [([-0.269, -0.088], [-0.045, 0.127]), ([0.026, -0.076], [0.255, 0.126])]
                : kind == .heron ? [([-0.201, -0.097], [-0.007, 0.146]), ([0.030, -0.109], [0.234, 0.126])]
                : kind.visit.soles.map { sole in
                    let middle = SIMD2(sole.center.x, sole.center.z - kind.visit.centerZ)
                    return ((middle - sole.size / 2) * kind.visit.height, (middle + sole.size / 2) * kind.visit.height)
                }
            XCTAssertEqual(pads.count, soles.count, kind.rawValue)
            for (pad, sole) in zip(pads, soles) {
                let center = SIMD2(pad.center.x, pad.center.z)
                let halfPeakRadius = SIMD2(pad.extents.x * 0.125, pad.extents.z * 0.09375)
                XCTAssertLessThan(simd_distance(center - halfPeakRadius, sole.min), 0.003, kind.rawValue)
                XCTAssertLessThan(simd_distance(center + halfPeakRadius, sole.max), 0.003, kind.rawValue)
            }
        }
    }

    @MainActor
    func testStageKeepsFeetAndShadowsOnTheSurfaceThroughMotionChanges() async throws {
        let office = VisitPlace(kind: .office, id: "lakeside")
        let terrace = VisitPlace(kind: .outdoor, id: "terrace")
        for kind in CompanionBody.allCases {
            let acting = VisitActing()
            let figure = acting.makeFigure(wardrobe(kind))
            let world = Entity()
            world.addChild(figure)
            let shadow = try XCTUnwrap(figure.findEntity(named: "contact-shadow"))
            for (visit, floor) in [(office, Float(0.030)), (terrace, Float.zero)] {
                acting.reduceMotion(false)
                acting.place(figure, in: visit)
                XCTAssertEqual(figure.visualBounds(relativeTo: world).min.y, floor, accuracy: 0.001)
                let forward = figure.orientation.act([0, 0, 1])
                let shot = VisitLighting.camera(visit: visit, typing: false, sheet: false, closeUp: false)
                let camera = simd_normalize((shot.eye - figure.position) * [1, 0, 1])
                XCTAssertGreaterThan(simd_dot(forward, camera), 0.97)
                acting.celebrate()
                for _ in 0..<8 { acting.tick(dt: 1.0 / 60, voice: 0) }
                XCTAssertGreaterThan(figure.position.y, floor + 0.002)
                XCTAssertEqual(shadow.position(relativeTo: world).y, floor + 0.004, accuracy: 0.0002)
                for pad in shadow.children {
                    XCTAssertEqual(pad.position(relativeTo: world).y, floor + 0.005, accuracy: 0.0002)
                }
                acting.reduceMotion(true)
                XCTAssertEqual(figure.position.y, floor, accuracy: 0.0002)
                XCTAssertEqual(shadow.position(relativeTo: world).y, floor + 0.004, accuracy: 0.0002)
            }
        }
    }

    @MainActor
    func testCustomDyeKeepsFacialDetailsAndPreservesTextureMaps() async throws {
        for kind in CompanionBody.allCases {
            var clean = wardrobe(kind)
            // The person's own colour, so the picture is the one from the file.
            if kind == .person { clean.look.outfit = "lagoon" }
            // The others in their own colour too. A dyed picture is made again whenever the cache has dropped it.
            if kind != .person, let own = AgentLook.colors.first(where: { color in
                var look = clean.look
                look.color = color
                return kind.dye(.coat, look: look) == nil
            }) { clean.look.color = own }
            var dyed = clean
            dyed.look.color = "#227CA6"
            dyed.look.outfit = "#F2B125"
            let actors = try [clean, dyed, clean].map { try XCTUnwrap(VisitCompanion($0)) }
            func material(_ slot: String, _ index: Int) throws -> PhysicallyBasedMaterial {
                let mesh = try XCTUnwrap(actors[index].root.findEntity(named: "Performance") as? ModelEntity)
                let materials = try XCTUnwrap(mesh.model?.materials)
                if #available(macOS 15, iOS 18, *) {
                    return try XCTUnwrap(materials.first { $0.name == slot } as? PhysicallyBasedMaterial)
                }
                let at = try XCTUnwrap(kind.materialNames.firstIndex(of: slot))
                XCTAssertEqual(materials.count, kind.materialNames.count)
                return try XCTUnwrap(materials.indices.contains(at) ? materials[at] as? PhysicallyBasedMaterial : nil)
            }
            if kind == .robot {
                // Painted metal changes its colour. A part with a picture gets a dyed picture instead.
                for name in ["CoatShell", "OutfitTrim"] {
                    let (first, second, third) = (try material(name, 0).baseColor, try material(name, 1).baseColor, try material(name, 2).baseColor)
                    if let plain = first.texture?.resource {
                        XCTAssertFalse(sameTexture(plain, try XCTUnwrap(second.texture?.resource)), name)
                    } else {
                        XCTAssertNotEqual(first.tint, second.tint, name)
                    }
                    XCTAssertEqual(first.tint, third.tint, name)
                }
                XCTAssertEqual(try material("Screen", 0).baseColor.tint, try material("Screen", 1).baseColor.tint)
                continue
            }
            if #available(macOS 15, iOS 18, *) {
                func named(_ role: CompanionColorRole) -> [String] { kind.materialNames.filter { kind.colorRole($0) == role } }
                let slots = kind == .bear
                    ? [["Body", "CocoaNap", "CocoaLid"], ["Outfit", "KnitNap"]]
                    : kind == .heron ? [["Body", "BodyNap"], ["Crest", "CrestNap"]]
                    : [[named(kind == .person ? .skin : .coat)[0]], [named(.outfit)[0]]]
                let body = try XCTUnwrap(material(slots[0][0], 1).baseColor.texture?.resource)
                let accent = try XCTUnwrap(material(slots[1][0], 1).baseColor.texture?.resource)
                XCTAssertFalse(sameTexture(body, accent))
                for group in slots {
                    let first = try XCTUnwrap(material(group[0], 1).baseColor.texture?.resource)
                    for slot in group.dropFirst() {
                        let next = try XCTUnwrap(material(slot, 1).baseColor.texture?.resource)
                        XCTAssertTrue(sameTexture(first, next), slot)
                    }
                }
            }
            let coat = try XCTUnwrap(kind.materialNames.first { kind.colorRole($0) == (kind == .person ? .outfit : .coat) })
            let face = try XCTUnwrap(["Face", "Patch", "IrisMerino", "FaceChestnut"].first(where: kind.materialNames.contains))
            for name in [coat, face] {
                let original = try material(name, 0)
                let paint = try material(name, 1)
                let last = try material(name, 2)
                let plain = try XCTUnwrap(original.baseColor.texture?.resource)
                let painted = try XCTUnwrap(paint.baseColor.texture?.resource)
                XCTAssertTrue(sameTexture(plain, try XCTUnwrap(last.baseColor.texture?.resource)), name)
                // Smooth faces and pure fuzz have no surface picture to keep.
                if let normal = original.normal.texture?.resource {
                    XCTAssertTrue(sameTexture(normal, try XCTUnwrap(paint.normal.texture?.resource)), name)
                } else {
                    XCTAssertTrue(name != coat || name.hasSuffix("Nap") || name.hasSuffix("Merino"), "\(kind) lost its coat's surface picture")
                    XCTAssertNil(paint.normal.texture, name)
                }
                if name == coat {
                    if #available(macOS 15, iOS 18, *) {
                        XCTAssertFalse(sameTexture(plain, painted), name)
                    } else {
                        XCTAssertNotEqual(original.baseColor.tint, paint.baseColor.tint)
                    }
                } else {
                    XCTAssertTrue(sameTexture(plain, painted), name)
                }
            }
        }
    }
}
#endif
