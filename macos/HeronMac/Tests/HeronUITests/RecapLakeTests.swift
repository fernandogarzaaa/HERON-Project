import XCTest
import SwiftUI
import HeronAvatar
import HeronCore
@testable import HeronUI

@MainActor
final class RecapLakeTests: XCTestCase {
    func test_theRecapStandsByThe3DLakeOfItsHourAndKeepsTheFlatOneWithoutIt() throws {
        XCTAssertEqual([13, 23].map { RecapLake.place(hour: $0).hour }, ["day", "night"])
        XCTAssertEqual(RecapLake.night.scene, "lake")
        guard AvatarPicture.canDraw else { throw XCTSkip("no graphics chip to draw with") }
        var clock = Date()
        let recap = try XCTUnwrap(RecapLake.behindRecap(RecapLake.place(hour: 13)))
        print("TIMING recap \(Int(-clock.timeIntervalSinceNow * 1000))")
        XCTAssertTrue(RecapLake.behindRecap(RecapLake.place(hour: 13), keptOnly: true) === recap, "a view finds it without drawing")
        clock = Date()
        let poster = try XCTUnwrap(RecapLake.behindYear)
        print("TIMING year \(Int(-clock.timeIntervalSinceNow * 1000))")
        XCTAssertTrue(RecapLake.keptYear === poster)
        XCTAssertEqual([poster.width, poster.height], [1080, 1350], "the size the picture is shared at")
        PlacePicture.isOn = false
        defer { PlacePicture.isOn = true }
        XCTAssertNil(RecapLake.behindYear)
        XCTAssertNil(RecapLake.behindRecap(RecapLake.place(hour: 13)))
    }

    /// The recap and the year's picture, as they were and as they are, when `HERON_PROOF_DIR` names a folder.
    func test_renderTheRecapAndTheYearBeforeAndAfter() async throws {
        guard let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty else { throw XCTSkip("HERON_PROOF_DIR is not set") }
        guard AvatarPicture.canDraw else { throw XCTSkip("no graphics chip to draw with") }
        defer {
            PlacePicture.isOn = true
            PlacePicture.rest()
        }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let model = AppModel(client: PreviewCoreClient(), preferences: DisplayPreferences(defaults: TestDefaults.make()))
        await model.recap.openNow()
        XCTAssertTrue(model.recap.isOpen)
        let year = RecapYear(year: 2026, jobs: 214, since: 1_772_323_200, months: [0, 0, 12, 18, 25, 31, 22, 9, 27, 30, 24, 16], workedSeconds: 346_000,
                             agents: [.init(id: "heron", name: "Heron", jobs: 120, workedSeconds: 200_000),
                                      .init(id: "ada", name: "Ada", jobs: 94, workedSeconds: 146_000)])
        for (on, when) in [(false, "before"), (true, "after")] {
            PlacePicture.isOn = on
            for dark in [false, true] {
                let theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: dark)
                let page = RecapView(model: model).environment(\.colorScheme, dark ? .dark : .light).environment(\.heronTheme, theme)
                    .environment(\.heronSnapshotMode, true).frame(width: 1180, height: 760).background(theme.window)
                let picture = try Snapshot.renderHosted(page, size: CGSize(width: 1180, height: 760), dark: dark)
                try Snapshot.pngData(picture).write(to: dir.appendingPathComponent("recap-\(dark ? "dark" : "light")-\(when).png"))
            }
            var faces: [String: CGImage] = [:]
            for id in YearPoster.cast(year) {
                faces[id] = on ? PlacePicture.figureNow(look: AgentLook(), mood: .done, in: RecapLake.night, pixels: 512)
                    : AvatarPicture.image(look: AgentLook(), mood: .done, framing: .full, pixels: 512)
            }
            let shared = try XCTUnwrap(YearPicture(YearPoster(year: year, choices: YearChoices(), faces: faces)))
            try shared.png.write(to: dir.appendingPathComponent("year-night-\(when).png"))
        }
    }
}
