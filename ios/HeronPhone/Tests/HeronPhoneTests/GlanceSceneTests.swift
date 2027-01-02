import HeronAvatar
import HeronGlance
import HeronPlaces
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest

@MainActor
final class GlanceSceneTests: XCTestCase {
    func testHeronIsAlsoKeptStandingByTheLakeAtEveryHour() {
        var glance = Glance(computer: "one", at: .now, waiting: 0, working: 1)
        XCTAssertTrue(glance.pictures.isEmpty)
        let names = ["waving", "fishing", "sleeping", "resting"].map { GlanceStore.name(for: $0) }
        glance.heron = .init(waving: names[0], fishing: names[1], sleeping: names[2], resting: names[3])
        XCTAssertEqual(glance.pictures.count, 4 + 4 * 4)
        let night = Glance.scenic(names[1], .night)
        XCTAssertNotEqual(night, Glance.scenic(names[1], .day))
        XCTAssertTrue(glance.pictures.contains(night))

        let store = GlanceStore(folder: FileManager.default.temporaryDirectory.appending(path: "glance-\(UUID().uuidString)"))
        defer { store.clear() }
        XCTAssertTrue(store.add(Data([1]), named: night))
        store.tidy(glance)
        XCTAssertNotNil(store.picture(night), "a picture of an hour is not swept away")
    }

    /// The lake widget as it was and as it is, for a reviewer, when `HERON_PROOF_DIR` names a folder. The widget itself runs
    /// only on a phone, so its layers are laid over each other here the same way.
    func test_renderTheLakeWidgetBeforeAndAfter() async throws {
        guard let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty else { throw XCTSkip("HERON_PROOF_DIR is not set") }
        guard AvatarPicture.canDraw else { throw XCTSkip("no graphics chip to draw with") }
        defer { PlacePicture.rest() }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let side: CGFloat = 170
        for sky in LakeSky.allCases {
            let colors = try XCTUnwrap(PlaceBook.shared.scenes[HeronPlace.lake]?.colors[sky.rawValue])
            let place = AvatarScenery(scene: HeronPlace.lake, hour: sky.rawValue, colors: colors)
            for (mood, name) in [(AvatarMood.fishing, "fishing"), (.waiting, "waving"), (.sleeping, "sleeping"), (.idle, "resting")] {
                let cut = await AvatarPicture.load(look: AgentLook(), mood: mood, framing: .full, pixels: 360)
                let standing = await PlacePicture.standing(look: AgentLook(), mood: mood, in: place, pixels: 512)
                let scene = try XCTUnwrap(standing), figure = try XCTUnwrap(cut)
                let before = ZStack(alignment: .topTrailing) {
                    Canvas { ctx, size in LakePainter(sky: sky, horizon: 0.5).draw(ctx, size) }
                    Image(decorative: figure, scale: 1).resizable().scaledToFit().frame(width: side * 0.72, height: side * 0.72).padding(.top, 8)
                }
                let after = Image(decorative: scene, scale: 1).resizable()
                for (view, when) in [(AnyView(before), "before"), (AnyView(after), "after")] {
                    let widget = ZStack(alignment: .bottomLeading) {
                        view
                        LinearGradient(colors: [GlanceDeep.color.opacity(0), GlanceDeep.color.opacity(0.88)], startPoint: UnitPoint(x: 0.5, y: 0.5), endPoint: UnitPoint(x: 0.5, y: 0.82))
                        Text("2 working").font(.headline).foregroundStyle(.white).padding(14)
                    }
                    .frame(width: side, height: side)
                    let renderer = ImageRenderer(content: widget)
                    renderer.scale = 3
                    let url = dir.appendingPathComponent("widget-\(sky.rawValue)-\(name)-\(when).png") as CFURL
                    let file = try XCTUnwrap(CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil))
                    CGImageDestinationAddImage(file, try XCTUnwrap(renderer.cgImage), nil)
                    XCTAssertTrue(CGImageDestinationFinalize(file))
                }
            }
        }
    }
}

/// The widgets' deep water colour, which is only public to the phone and the Watch.
private enum GlanceDeep {
    static let color = Color(.sRGB, red: 0x0B / 255, green: 0x18 / 255, blue: 0x30 / 255)
}
