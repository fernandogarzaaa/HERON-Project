import XCTest
import SwiftUI
import HeronCore
@testable import HeronUI

/// The lake on Today: its sky, what the heron does, and what touches the water.
@MainActor
final class LakeViewTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_795_003_200)

    func test_skyFollowsTheHour() {
        XCTAssertEqual([4, 5, 8, 9, 16, 17, 20, 21, 0].map(LakeSky.at(hour:)),
                       [.night, .dawn, .dawn, .day, .day, .dusk, .dusk, .night, .night])
    }

    func test_catchDipsThenLiftsAFishThenStandsAgain() {
        XCTAssertEqual(LakePose.at(sinceCatch: nil, sinceLook: nil), LakePose())
        let down = LakePose.at(sinceCatch: 0.4, sinceLook: nil)
        XCTAssertEqual(down.neckDegrees, -100, accuracy: 0.01)
        XCTAssertEqual(down.fishOpacity, 1, accuracy: 0.01)
        let up = LakePose.at(sinceCatch: 1, sinceLook: nil)
        XCTAssertEqual(up.neckDegrees, 0, accuracy: 0.01)
        XCTAssertEqual(up.fishOpacity, 1, accuracy: 0.01)
        XCTAssertEqual(LakePose.at(sinceCatch: LakePose.catchDuration, sinceLook: nil), LakePose())
    }

    func test_onlyWaterMakesRings() {
        let scene = LakeScene()
        scene.tap(at: CGPoint(x: 300, y: 60), now: now)
        XCTAssertTrue(scene.rings.isEmpty, "the sky does not ripple")
        scene.tap(at: CGPoint(x: 300, y: 180), now: now)
        XCTAssertEqual(scene.rings.count, 2)
        XCTAssertEqual(scene.lookedAt, now)
        scene.hover(at: CGPoint(x: 310, y: 180), now: now.addingTimeInterval(0.2))
        scene.hover(at: CGPoint(x: 320, y: 180), now: now.addingTimeInterval(0.25))
        XCTAssertEqual(scene.rings.count, 3, "rings under a moving pointer keep their distance")
        scene.hover(at: CGPoint(x: 330, y: 180), now: now.addingTimeInterval(10))
        XCTAssertEqual(scene.rings.count, 1, "finished rings are dropped")
    }

    func test_aPointInTheViewMapsToTheScene() {
        let view = CGSize(width: 450, height: 180)
        let corner = LakeGeometry.scenePoint(CGPoint(x: 450, y: 180), in: view)
        XCTAssertEqual(corner.x, 900, accuracy: 0.01)
        XCTAssertEqual(corner.y, 220, accuracy: 0.01)
    }

    func test_finishingADueTaskFromTodayMarksItDone() async throws {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: now)
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        await model.today.load()
        let due = try XCTUnwrap(model.today.summary?.dueTasks.first)
        XCTAssertTrue(model.tasks.tasks.isEmpty, "Tasks was never opened")
        let finished = await model.finishDueTask(due.id)
        XCTAssertTrue(finished)
        XCTAssertEqual(model.tasks.tasks.first { $0.id == due.id }?.status, "done")
        let again = await model.finishDueTask(due.id)
        XCTAssertFalse(again, "a finished task is not opened again")
        XCTAssertEqual(model.tasks.tasks.first { $0.id == due.id }?.status, "done")
    }

    /// Pictures for a reviewer when `HERON_PROOF_DIR` names a folder; otherwise it checks that each frame draws.
    func test_everySkyDraws() throws {
        var dir: URL?
        if let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty { dir = URL(fileURLWithPath: path, isDirectory: true) }
        if let dir { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        var pictures: [Data] = []
        for (hour, sinceCatch) in [(7, 0.4), (13, 1.0), (19, 5.0), (23, 5.0)] {
            let painter = LakePainter(palette: LakeSky.at(hour: hour).palette, hour: hour, now: now, still: false,
                                      rings: [LakeScene.Ring(center: CGPoint(x: 400, y: 180), width: 80, start: now.addingTimeInterval(-0.6))],
                                      lookedAt: nil, caughtAt: now.addingTimeInterval(-sinceCatch), legRing: .white)
            let image = try Snapshot.render(Canvas { ctx, size in painter.draw(ctx, size) }.frame(width: 900, height: 180), width: 900, height: 180)
            let png = try Snapshot.pngData(image)
            XCTAssertGreaterThan(png.count, 5_000)
            pictures.append(png)
            if let dir { try png.write(to: dir.appendingPathComponent("lake-\(hour).png")) }
        }
        XCTAssertEqual(Set(pictures).count, 4, "each sky looks different")
    }
}
