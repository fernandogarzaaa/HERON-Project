import simd
import XCTest
import HeronPlaces
@testable import HeronAvatar
@testable import HeronPhone

/// The finished page must never be inside Heron: it stays hidden while the dive bends Heron forward over it.
@MainActor
final class LakePageTests: XCTestCase {
    func testDismissalBeforeRiseCancelsThePageUntilTheNextDive() {
        var page = LakePage()
        page.dive()
        page.hold(false)
        page.rose()
        page.step(LakePage.wait)
        XCTAssertFalse(page.isShown)
        page.step(LakePage.entrance)
        XCTAssertFalse(page.isShown)
        page.dive()
        page.rose()
        page.step(LakePage.wait)
        XCTAssertTrue(page.isShown)
        page.step(LakePage.entrance)
        XCTAssertEqual(page.placement.scale, 1)
    }

    func testOnlyADiveCanRevealAPageOnRise() {
        var page = LakePage()
        page.rose()
        page.step(LakePage.wait)
        XCTAssertFalse(page.isShown)
        page.dive()
        page.rose()
        page.hold(false)
        page.step(LakePage.wait)
        XCTAssertFalse(page.isShown)
    }

    #if os(iOS)
    func testHeronStepsOutOfTheWayOnlyWhenATallPanelLeavesTheCameraBehindIt() {
        let world = LakeWorld(heron: AgentLook(), sky: .day)
        world.fit(CGSize(width: 440, height: 956))
        world.show(sky: .day, place: HeronPlace(), heron: AgentLook(), mood: .idle, bots: ["a", "b", "c"].map { LakeBot(id: $0, look: AgentLook(), mood: .idle) })
        world.look(at: "c", free: 560)
        XCTAssertFalse(world.heronBlocks, "the camera is past Heron")
        world.look(at: "c", free: 250)
        XCTAssertTrue(world.heronBlocks, "the camera had to go back behind Heron")
        XCTAssertNotEqual(world.who(at: world.spot("heron", up: 1)), "heron", "nobody touches a Heron they can't see")
        world.look(at: "heron", free: 250)
        XCTAssertFalse(world.heronBlocks)
        world.lookAtAll()
        XCTAssertFalse(world.heronBlocks)
    }

    func testACallShowsEveryFaceAtTheSameHeightAboveTheCard() {
        let world = LakeWorld(heron: AgentLook(), sky: .day), size = CGSize(width: 440, height: 956), team = ["a", "b", "c"]
        world.fit(size)
        world.show(sky: .day, place: HeronPlace(), heron: AgentLook(), mood: .idle, bots: team.map { LakeBot(id: $0, look: AgentLook(), mood: .idle) })
        for still in [false, true] {
            world.still = still
            let faces = team.map { id -> CGFloat in
                world.lookAtAll()
                for _ in 0..<180 { world.step(1 / 60) }
                world.face(id, free: size.height * 0.8)
                for _ in 0..<240 { world.step(1 / 60) }
                return world.spot(id, up: 1.1).y / size.height
            }
            for (id, face) in zip(team, faces) {
                XCTAssertEqual(face, faces[2], accuracy: 0.03, "\(id), still: \(still)")
                XCTAssertLessThan(face, 0.5, "\(id) is behind the card")
            }
        }
    }

    func testTheCameraFliesOverHeronAndNeverThroughIt() {
        let world = LakeWorld(heron: AgentLook(), sky: .day), team = ["a", "b", "c", "d", "e"]
        for size in [CGSize(width: 440, height: 956), CGSize(width: 375, height: 667)] {
            world.fit(size)
            world.show(sky: .day, place: HeronPlace(), heron: AgentLook(), mood: .idle, bots: team.map { LakeBot(id: $0, look: AgentLook(), mood: .idle) })
            for id in ["c", "d", "e"] {
                for (name, way) in [("call", { world.face(id, free: size.height * 0.8) }), ("home", { world.lookAtAll() }), ("panel", { world.look(at: id, free: size.height / 2) }), ("back", { world.lookAtAll() })] as [(String, () -> Void)] {
                    way()
                    for _ in 0..<180 {
                        world.step(1 / 60)
                        if abs(world.eye.x) < 0.75, abs(world.eye.z) < 0.6 { XCTAssertGreaterThan(world.eye.y, 2.4, "\(id), \(name)") }
                    }
                }
            }
        }
    }

    func testTheCameraStaysLowWhenItLeavesSomeoneBesideHeron() {
        let world = LakeWorld(heron: AgentLook(), sky: .day), size = CGSize(width: 390, height: 844), team = ["a", "b", "c", "d", "e"]
        world.fit(size)
        world.show(sky: .day, place: HeronPlace(), heron: AgentLook(), mood: .idle, bots: team.map { LakeBot(id: $0, look: AgentLook(), mood: .idle) })
        for id in ["a", "b"] {
            for (name, way) in [("ask", { world.look(at: id, free: size.height / 2) }), ("home", { world.lookAtAll() })] as [(String, () -> Void)] {
                world.face(id, free: size.height * 0.8)
                for _ in 0..<240 { world.step(1 / 60) }
                var eyes = [world.eye.y]
                way()
                for _ in 0..<240 {
                    world.step(1 / 60)
                    eyes.append(world.eye.y)
                }
                XCTAssertLessThan(eyes.max()!, max(eyes.first!, eyes.last!) + 0.25, "\(id), \(name)")
            }
        }
    }

    func testTheCameraNeverRestsInsideAHeronThatShows() {
        let world = LakeWorld(heron: AgentLook(), sky: .day), team = ["a", "b", "c", "d", "e"]
        for size in [CGSize(width: 440, height: 956), CGSize(width: 390, height: 844), CGSize(width: 375, height: 667)] {
            world.fit(size)
            world.show(sky: .day, place: HeronPlace(), heron: AgentLook(), mood: .idle, bots: team.map { LakeBot(id: $0, look: AgentLook(), mood: .idle) })
            world.still = true
            for id in team {
                for part in stride(from: 0.31, through: 0.95, by: 0.01) {
                    world.look(at: id, free: size.height * part)
                    world.step(1 / 60)
                    if hypot(world.eye.x, world.eye.z) < 0.8, world.eye.y < 2.4 { XCTAssertTrue(world.heronBlocks, "\(id), \(part)") }
                }
            }
        }
    }

    func testDryGroundCancelsTheLeapAndDelayedRipplesAcrossAReturnToWater() {
        let world = LakeWorld(heron: AgentLook(), sky: .day)
        world.fit(CGSize(width: 390, height: 844))
        world.waiting = "heron"
        let tap = CGPoint(x: 195, y: 700)
        XCTAssertTrue(world.tapWater(tap))
        world.step(1 / 60)
        XCTAssertTrue(world.showsWaterEffects)
        world.stageGround = .outdoor
        XCTAssertFalse(world.tapWater(tap))
        XCTAssertFalse(world.showsWaterEffects)
        world.step(1 / 60)
        XCTAssertFalse(world.showsWaterEffects)
        world.stageGround = .water
        XCTAssertFalse(world.showsWaterEffects)
        for _ in 0..<30 {
            world.step(1 / 60)
            if world.showsWaterEffects { return XCTFail("Old splashes must not replay after returning to water") }
        }
        XCTAssertTrue(world.tapWater(tap))
        world.step(1 / 60)
        XCTAssertTrue(world.showsWaterEffects)
    }

    func testDryGroundSuppressesIdleRipplesAndSplashFeedback() {
        let world = LakeWorld(heron: AgentLook(), sky: .day)
        world.stageGround = .outdoor
        for _ in 0..<150 { world.step(1 / 60) }
        XCTAssertFalse(world.showsWaterEffects)
        var splashes = 0
        world.onSplash = { splashes += 1 }
        world.stageGround = .indoor
        world.heron.onSplash?()
        world.step(1 / 60)
        XCTAssertEqual(splashes, 0)
        XCTAssertFalse(world.showsWaterEffects)
        world.stageGround = .water
        world.heron.onSplash?()
        world.step(1 / 60)
        XCTAssertEqual(splashes, 1)
        XCTAssertTrue(world.showsWaterEffects)
    }
    #endif

    func test_thePageWaitsUntilHeronIsUpAndThenPopsOut() {
        var page = LakePage()
        page.dive()
        for _ in 0..<60 { page.step(1 / 60) }
        XCTAssertFalse(page.isShown, "nothing shows before Heron comes up")
        page.rose()
        for _ in 0..<Int((LakePage.wait - 0.05) * 60) { page.step(1 / 60) }
        XCTAssertFalse(page.isShown, "still bent forward shortly after coming up")
        var firstScale: Float?
        for _ in 0..<6 {
            page.step(1 / 60)
            if page.isShown, firstScale == nil { firstScale = page.placement.scale }
        }
        XCTAssertTrue(page.isShown)
        XCTAssertEqual(try XCTUnwrap(firstScale), LakePage.startScale, accuracy: 0.1, "it pops out small, from the beak")
        var biggest: Float = 0
        for _ in 0..<30 {
            page.step(1 / 60)
            biggest = max(biggest, page.placement.scale)
        }
        XCTAssertGreaterThan(biggest, 1.02, "the pop goes a little past its size")
        XCTAssertEqual(page.placement.scale, 1, accuracy: 0.001)
        XCTAssertEqual(simd_distance(page.placement.at, LakePage.rest), 0, accuracy: 0.001)
    }

    func test_reduceMotionAndTheBookShowAndTakeThePageAtOnce() {
        var page = LakePage()
        page.hold(true)
        XCTAssertTrue(page.isShown)
        XCTAssertEqual(page.placement.scale, 1)
        page.hold(false)
        XCTAssertFalse(page.isShown)
        page.rose()
        page.hold(false)
        for _ in 0..<60 { page.step(1 / 60) }
        XCTAssertFalse(page.isShown, "a page taken away does not come back by itself")
    }

    /// A dive at 60 pictures a second. The page follows the same moments as in `LakeCharacter`: hidden when the dive starts,
    /// waiting from `rise`. Every picture the page shows, Heron's chest, head and beak must be behind its back face.
    func test_thePageNeverShowsWhileHeronIsBentOverIt() throws {
        let model = try XCTUnwrap(CharacterWorkshop.shared.model(AgentLook(), light: false))
        let motion = try XCTUnwrap(CharacterMotion(model))
        let body = BodyShape(model)
        let dt: Float = 1 / 60
        var time: Float = 0
        func step() -> [String] {
            time += dt
            motion.step("stand", seated: false, time: time, dt: dt, still: false, mouth: nil, owner: nil, eye: nil)
            return motion.events()
        }
        for _ in 0..<30 { _ = step() }
        var page = LakePage()
        page.dive()
        motion.react("plunge", at: time)
        var bentAndHidden = 0, shownWhileBent = 0, shownUpright = 0, roseAt: Float?
        for _ in 0..<240 {
            let events = step()
            if events.contains("rise") { page.rose(); roseAt = time }
            page.step(dt)
            let bent = body.reachesPast(page, joints: motion.joints)
            if bent, !page.isShown { bentAndHidden += 1 }
            if bent, page.isShown { shownWhileBent += 1 }
            if !bent, page.isShown { shownUpright += 1 }
        }
        XCTAssertNotNil(roseAt, "the dive comes up")
        XCTAssertGreaterThan(bentAndHidden, 30, "the dive does bend Heron over the page")
        XCTAssertEqual(shownWhileBent, 0, "the page showed while Heron was bent over it")
        XCTAssertGreaterThan(shownUpright, 30, "the page shows once Heron is upright")
    }

    #if os(iOS)
    func test_reduceMotionHoldsThePageWhileStanding() {
        let heron = LakeCharacter(AgentLook(), rich: false)
        heron.dive(still: true)
        XCTAssertTrue(heron.holdsPage)
        heron.step(1 / 60, still: true, voice: nil, eye: nil, at: 0)
        XCTAssertTrue(heron.holdsPage)
    }
    #endif
}

/// Where the vertices of Heron's body, head and beak are, from the joints the movement gives.
private struct BodyShape {
    private let model: CharacterModel
    private let index: [String: Int]

    init(_ model: CharacterModel) {
        self.model = model
        index = Dictionary(uniqueKeysWithValues: model.bones.enumerated().map { ($1.name, $0) })
    }

    /// The page's four corners at rest, in the character's space (the page is tilted back by 0.12).
    private static let corners: [SIMD3<Float>] = ([Float(-1), 1]).flatMap { sx -> [SIMD3<Float>] in
        ([Float(-1), 1]).map { sy -> SIMD3<Float> in
            let c = cos(Float(-0.12)), s = sin(Float(-0.12)), y = sy * Float(0.22)
            return LakePage.rest + SIMD3(sx * 0.17, y * c, y * s)
        }
    }

    /// Whether the body, head or beak is in front of the back of the page, within its outline, as the page is placed now.
    func reachesPast(_ page: LakePage, joints: [CharacterMotion.Joint]) -> Bool {
        let (scale, at) = page.placement
        let shift = at - LakePage.rest
        let corners = Self.corners.map { LakePage.rest + ($0 - LakePage.rest) * scale + shift }
        let back = corners.map(\.z).min()! - 0.006 * scale
        let lowY = corners.map(\.y).min()! - 0.02, highY = corners.map(\.y).max()! + 0.02, halfX = 0.17 * scale + 0.02
        let unit = model.stretch * AvatarCharacter.tall
        for part in model.parts where ["body", "head", "jaw", "jawTop"].contains(part.bone) {
            for v in part.places {
                var p = v
                var bone: String? = part.bone
                while let name = bone, let i = index[name] {
                    let j = joints[i]
                    p = j.turn.act(p * j.size) + j.place
                    bone = model.bones[i].parent
                }
                p *= unit
                if abs(p.x) < halfX, p.y > lowY, p.y < highY, p.z > back - 0.002 { return true }
            }
        }
        return false
    }
}
