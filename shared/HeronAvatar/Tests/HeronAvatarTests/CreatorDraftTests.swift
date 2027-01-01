import SceneKit
import simd
import XCTest
@testable import HeronAvatar

final class CreatorDraftTests: XCTestCase {
    func testEachControlChangesOnlyItsOwnFieldAndReverts() {
        var original = AgentLook()
        original.body = "person"
        original.color = "#235681"
        original.desk = "lamp"
        let hats = AgentLook.hats.map { CreatorHat($0) }
        let parts = CreatorPart.available(original)
        XCTAssertEqual(parts.count, 12)
        XCTAssertEqual(Set(parts.map(\.field)).count, 12)
        for part in parts {
            for value in part.choices(hats) {
                var draft = CreatorDraft(original)
                var next = original
                next[keyPath: part.field] = value
                draft.edit(next)
                XCTAssertEqual(draft.look[keyPath: part.field], value)
                XCTAssertEqual(draft.saved, original)
                draft.resolve(keepDraft: false)
                XCTAssertEqual(draft.look, original)
                XCTAssertFalse(draft.dirty)
            }
        }
        for body in AgentLook.bodies where body != "person" {
            original.body = body
            XCTAssertFalse(CreatorPart.available(original).contains(.skin))
            XCTAssertFalse(CreatorPart.available(original).contains(.hair))
        }
    }

    func testDescriptionCannotWinAfterEditAndRevertOrUnlockAHat() {
        var draft = CreatorDraft(AgentLook())
        let first = draft.ask()
        var next = draft.look
        next.hat = "wizard"
        draft.edit(next)
        draft.resolve(keepDraft: false)
        XCTAssertEqual(draft.accept(first, next, hats: [CreatorHat("wizard")]), .late)
        let second = draft.ask()
        XCTAssertEqual(draft.accept(second, next, hats: [CreatorHat("wizard", requirement: "At 25 jobs")]), .locked)
        XCTAssertFalse(draft.dirty)
        var unknown = draft.look
        unknown.hair = "antlers"
        XCTAssertEqual(draft.accept(draft.ask(), unknown, hats: [CreatorHat("wizard")]), .unsupported)
        XCTAssertFalse(draft.dirty)
        let third = draft.ask()
        XCTAssertEqual(draft.accept(third, next, hats: [CreatorHat("wizard")]), .used)
        XCTAssertEqual(draft.look, next)
    }

    func testRefreshPreservesDraftAndRebasesRevert() {
        var draft = CreatorDraft(AgentLook())
        var local = draft.look, remote = draft.look
        local.wear = "backpack"
        remote.mark = "heart"
        draft.edit(local)
        let token = draft.ask()
        draft.receive(remote)
        XCTAssertTrue(draft.conflict)
        XCTAssertEqual(draft.look, local)
        XCTAssertEqual(draft.accept(token, remote, hats: [CreatorHat("none")]), .late)
        draft.resolve(keepDraft: true)
        XCTAssertTrue(draft.dirty)
        XCTAssertFalse(draft.conflict)
        draft.resolve(keepDraft: false)
        XCTAssertEqual(draft.look, remote)
        draft.receive(local)
        XCTAssertEqual(draft.look, local)
        XCTAssertFalse(draft.dirty)
    }

    func testServerColourRulesAndLegacyDefaults() throws {
        XCTAssertEqual(AgentLook.creatorColour("#FFAA00"), "#ffe100")
        XCTAssertEqual(AgentLook.creatorColour("#8000FF"), "#ff00ee")
        XCTAssertEqual(AgentLook.creatorColour("#123ABC"), "#123abc")
        XCTAssertEqual(AgentLook.creatorColour("clay"), "clay")
        let old = try JSONDecoder().decode(AgentLook.self, from: Data(#"{"body":"cat"}"#.utf8))
        XCTAssertEqual(old.wear, "none")
        XCTAssertEqual(old.desk, "plant")
        XCTAssertEqual(AgentLook().wear, "scarf")
    }

    func testMalformedSuggestionsAndResetReceiptsDoNotReplaceValidCharacters() throws {
        let allowed = AgentLook.hats.map { CreatorHat($0) }
        var valid = AgentLook()
        valid.body = "person"
        valid.color = "#134a8f"
        valid.wear = "backpack"
        let all = CreatorPart.allCases
        var draft = CreatorDraft(valid)
        for field in all {
            var invalid = valid
            invalid[keyPath: field.field] = "unknown"
            let token = draft.ask()
            XCTAssertNotEqual(draft.accept(token, invalid, hats: allowed), .used, field.rawValue)
            XCTAssertEqual(draft.look, valid)
            let keys = ["body", "build", "color", "outfit", "skin", "hair", "face", "wear", "hat", "glasses", "mark", "desk"]
            let fields = Dictionary(uniqueKeysWithValues: zip(keys, all.map { invalid[keyPath: $0.field] }))
            let bytes = try JSONSerialization.data(withJSONObject: ["id": "heron", "look": fields] as [String: Any])
            XCTAssertThrowsError(try CreatorReceipt.read(bytes, agent: "heron", requested: nil), field.rawValue)
        }
    }

    func testBodyPickerKeepsTheFaceVisibleWithRearAccessories() {
        for wear in AgentLook.wears {
            var look = AgentLook()
            look.wear = wear
            for part in CreatorPart.allCases {
                let rear = (wear == "cape" || wear == "backpack") && (part == .wear || part == .outfit)
                XCTAssertEqual(part.previewAngle(for: look) > 90, rear)
            }
        }
    }

    func testIncompleteAcknowledgementDoesNotBecomeDefaultLook() {
        let data = Data(#"{"id":"heron","look":{}}"#.utf8)
        XCTAssertThrowsError(try CreatorReceipt.read(data, agent: "heron", requested: AgentLook()))
        XCTAssertThrowsError(try CreatorReceipt.read(data, agent: "heron", requested: nil))
    }
}

@MainActor
final class CreatorCoverageTests: XCTestCase {
    private let hats = AgentLook.hats.map { CreatorHat($0) }

    func testControlsExposeTheRightWireChoices() async {
        let colours = AgentLook.colors + ["#c8473b", "#f2e13c", "#8a5f43", "#f7f5f0"]
        let options: [(CreatorPart, WritableKeyPath<AgentLook, String>, [String])] = [
            (.body, \.body, AgentLook.bodies), (.build, \.build, AgentLook.builds),
            (.color, \.color, colours), (.outfit, \.outfit, colours),
            (.skin, \.skin, AgentLook.skins), (.hair, \.hair, AgentLook.hairs),
            (.face, \.face, AgentLook.faces), (.wear, \.wear, AgentLook.wears),
            (.hat, \.hat, AgentLook.hats), (.glasses, \.glasses, AgentLook.glassesKinds),
            (.mark, \.mark, AgentLook.marks), (.desk, \.desk, AgentLook.desks)
        ]
        XCTAssertEqual(options.count, CreatorPart.allCases.count)
        for (part, field, values) in options {
            XCTAssertEqual(part.field, field, part.rawValue)
            XCTAssertEqual(part.choices(hats), values, part.rawValue)
        }
    }

    private func preview(_ look: AgentLook) async throws -> AvatarStage {
        let made = await CompanionLibrary.made(look, light: false)
        let model = try XCTUnwrap(made, "\(look)")
        let stage = AvatarStage(look: look, mood: .idle, framing: .full, light: false, model: model)
        XCTAssertTrue(stage.prepareStudio(), "\(look)")
        stage.fit(CGSize(width: 320, height: 236))
        stage.studioAngle(0)
        stage.step(0, still: true)
        return stage
    }

    private func appearance(_ root: SCNNode) throws -> Int {
        let nodes = [root] + root.childNodes { node, _ in node.geometry != nil }
        var digest = Hasher()
        var vertices = 0
        for node in nodes where !node.isHidden {
            guard let mesh = node.geometry, mesh.elementCount > 0 else { continue }
            let positions = mesh.sources(for: .vertex)
            vertices += try XCTUnwrap(positions.first).vectorCount
            for source in positions + mesh.sources(for: .color) {
                source.data.withUnsafeBytes { digest.combine(bytes: $0) }
            }
        }
        for paint in nodes.flatMap({ $0.geometry?.materials ?? [] }) {
            guard let dye = (paint.value(forKey: "heronDye") as? NSValue)?.scnVector4Value else { continue }
            digest.combine([dye.x, dye.y, dye.z, dye.w].map { Float($0) })
        }
        XCTAssertGreaterThan(vertices, 0)
        return digest.finalize()
    }

    func testEveryChoiceProducesDistinctGeometryOrPaint() async throws {
        for part in CreatorPart.allCases where part != .build {
            var look = AgentLook()
            look.wear = "none"
            look.desk = ""
            if [.hair, .skin, .color, .outfit].contains(part) { look.body = "person" }
            var values = part.choices(hats)
            if part == .color || part == .outfit { values.append("#357a89") }
            var seen: [Int: String] = [:]
            for value in values {
                look[keyPath: part.field] = value
                let sample: Int
                if part == .desk {
                    sample = try appearance(OfficeCharacter.trinket(value, night: false))
                } else {
                    let stage = try await preview(look)
                    sample = try appearance(stage.scene.rootNode)
                }
                if let same = seen.updateValue(value, forKey: sample) {
                    XCTFail("\(part.rawValue) has identical geometry and paint for \(same) and \(value)")
                }
            }
        }
    }

    func testFullPreviewHasSpaceBetweenTheFeetAndTheBottomEdge() async throws {
        for body in AgentLook.bodies {
            var look = AgentLook()
            look.body = body
            let stage = try await preview(look)
            let lens = try XCTUnwrap(stage.camera.camera)
            let floor = stage.camera.simdConvertPosition(.zero, from: nil)
            let halfHeight = -floor.z * tan(Float(lens.fieldOfView) * .pi / 360)
            let margin = (halfHeight + floor.y) / (2 * halfHeight)
            XCTAssertGreaterThan(margin, 0.065, body)
            XCTAssertLessThan(margin, 0.12, body)
        }
    }

    func testStudioLensesLeaveDarkEyesVisible() async throws {
        var look = AgentLook()
        look.body = "person"
        look.skin = "s5"
        look.glasses = "round"
        let stage = try await preview(look)
        let lenses = stage.scene.rootNode.childNodes { node, _ in
            guard let material = node.geometry?.firstMaterial else { return false }
            return material.lightingModel == .constant && !material.writesToDepthBuffer && material.transparency < 1
        }
        let lens = try XCTUnwrap(lenses.first?.geometry?.firstMaterial)
        XCTAssertGreaterThan(lens.transparency, 0)
        XCTAssertLessThanOrEqual(lens.transparency, 0.03)
    }

    func testFrogFlowerSitsAboveTheEyeAndTouchesTheHead() async throws {
        var look = AgentLook()
        look.body = "frog"
        look.wear = "none"
        look.hat = "flower"
        for light in [false, true] {
            let made = await CompanionLibrary.made(look, light: light)
            let model = try XCTUnwrap(made)
            let eye = try XCTUnwrap(model.bones.first { $0.name == "eyeR" })
            let head = model.parts.filter { $0.bone == "head" }
            let petals = try XCTUnwrap(head.first { $0.material == "cloth" })
            let centre = try XCTUnwrap(head.first { $0.material == "felt" })
            let lowest = try XCTUnwrap((petals.places + centre.places).map(\.y).min())
            XCTAssertGreaterThan(lowest, eye.rest.y + 0.015)
            let pin = centre.places.reduce(SIMD3<Float>.zero, +) / Float(centre.places.count)
            let style = try XCTUnwrap(model.style)
            let body = CompanionBody.frog
            let scene = try SCNScene(url: XCTUnwrap(body.url), options: [.convertToYUp: true])
            let sculpture = try XCTUnwrap(scene.rootNode.childNodes { node, _ in node.geometry != nil }.first)
            let points = try XCTUnwrap(sculpture.geometry?.sources(for: .vertex).first)
            let place = pin / style.height + body.binding.head
            var distance = Float.infinity
            points.data.withUnsafeBytes { bytes in
                for i in stride(from: 0, to: points.vectorCount, by: 3) {
                    let at = points.dataOffset + i * points.dataStride
                    let p = SIMD3(bytes.loadUnaligned(fromByteOffset: at, as: Float.self), bytes.loadUnaligned(fromByteOffset: at + 4, as: Float.self),
                                  bytes.loadUnaligned(fromByteOffset: at + 8, as: Float.self))
                    distance = min(distance, simd_distance(sculpture.simdConvertPosition(p, to: nil), place))
                }
            }
            XCTAssertLessThan(distance * style.height, 0.05)
        }
    }

    func testBuildChangesSizeWithoutMovingTheFullLengthCamera() async throws {
        var look = AgentLook()
        look.wear = "none"
        var sizes: [String: SIMD2<Float>] = [:]
        var camera: SIMD3<Float>?
        for build in CreatorPart.build.choices(hats) {
            look.build = build
            let stage = try await preview(look)
            let skins = stage.scene.rootNode.childNodes { node, _ in node.skinner != nil }
            let skin = try XCTUnwrap(skins.first, build)
            let (x, y, z, _) = skin.simdWorldTransform.columns
            sizes[build] = [simd_length(SIMD3(x.x, y.x, z.x)), simd_length(SIMD3(x.y, y.y, z.y))]
            if let camera {
                XCTAssertLessThan(simd_distance(camera, stage.camera.simdPosition), 0.0001, build)
            }
            camera = stage.camera.simdPosition
        }
        let regular = try XCTUnwrap(sizes["regular"])
        let small = try XCTUnwrap(sizes["small"])
        XCTAssertGreaterThan(regular.min(), 0)
        XCTAssertLessThan(small.x, regular.x)
        XCTAssertLessThan(small.y, regular.y)
        XCTAssertGreaterThan(try XCTUnwrap(sizes["tall"]).y, regular.y)
        XCTAssertGreaterThan(try XCTUnwrap(sizes["round"]).x, regular.x)
    }
}
