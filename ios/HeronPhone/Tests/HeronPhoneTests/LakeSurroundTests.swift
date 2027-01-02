import HeronAvatar
import HeronPlaces
import XCTest
@testable import HeronPhone

@MainActor
final class LakeSurroundTests: XCTestCase {
    #if os(iOS)
    /// Opening the lake must not wait for the 3D place. The painted ground stays until that place lands.
    func testInitReturnsBeforeSceneryIsBuilt() async {
        let world = LakeWorld(heron: AgentLook(), sky: .day)
        XCTAssertFalse(world.hasScenery, "init returned before the 3D place was built")
        await waitUntil { world.hasScenery }
        XCTAssertTrue(world.hasScenery, "the 3D place still has to arrive after init")
        XCTAssertGreaterThan(world.scene.fogEndDistance, 0)
        XCTAssertEqual(world.camera.camera?.wantsDepthOfField, true)
    }

    /// A place that is no longer wanted must not land after a fast change.
    func testAStaleBuildIsDroppedAfterAFastPlaceChange() async throws {
        let world = LakeWorld(heron: AgentLook(), sky: .day)
        XCTAssertFalse(world.hasScenery)
        var painted = HeronPlace()
        painted.water = "#e58fb0"
        world.show(sky: .day, place: painted, heron: AgentLook(), mood: .idle, bots: [])
        XCTAssertFalse(world.hasScenery)
        _ = await PlaceScenery.made("lake", hour: "day", colors: PlaceBook.shared.scenes["lake"]?.colors["day"] ?? [])
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(world.hasScenery, "the lake that was left must not arrive")
        XCTAssertEqual(world.scene.fogEndDistance, 0)
        XCTAssertEqual(world.camera.camera?.wantsDepthOfField, false)
    }

    private func waitUntil(_ ready: () -> Bool, timeout: TimeInterval = 60) async {
        let end = Date().addingTimeInterval(timeout)
        while !ready(), Date() < end {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }
    #endif
}
