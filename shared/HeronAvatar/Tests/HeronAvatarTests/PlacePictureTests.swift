import XCTest
import CoreGraphics
@testable import HeronAvatar

@MainActor
final class PlacePictureTests: XCTestCase {
    private static let lake = AvatarScenery(scene: "lake", hour: "day",
                                            colors: ["#A9CDEB", "#E6F1F8", "#FFFFFF", "#9DB9C6", "#6E93A0", "#8FBAD0", "#4F86A6", "#3F6650"])

    func testAPlaceBecomesAPictureOnceAndNotAtAllWhenSwitchedOff() throws {
        guard AvatarPicture.canDraw else { throw XCTSkip("no graphics chip to draw with") }
        func picture(_ place: AvatarScenery) -> CGImage? {
            PlacePicture.backdrop(of: place, width: 320, height: 240, horizon: 0.5, feet: 0.88, tall: 0.4)
        }
        let first = try XCTUnwrap(picture(Self.lake))
        XCTAssertEqual([first.width, first.height], [320, 240])
        XCTAssertTrue(picture(Self.lake) === first, "the same place is drawn once")
        XCTAssertNil(picture(AvatarScenery(scene: "nowhere", hour: "day", colors: Self.lake.colors)))
        PlacePicture.isOn = false
        defer { PlacePicture.isOn = true }
        XCTAssertNil(picture(Self.lake), "the flat drawing serves then")
    }

    func testAStandingCharacterFillsItsPictureAndOneAloneLeavesTheCornersClear() async throws {
        guard AvatarPicture.canDraw else { throw XCTSkip("no graphics chip to draw with") }
        defer { PlacePicture.rest() }
        let standing = await PlacePicture.standing(look: AgentLook(), mood: .fishing, in: Self.lake, pixels: 360)
        let alone = await PlacePicture.figure(look: AgentLook(), mood: .done, in: Self.lake, pixels: 360)
        let whole = try XCTUnwrap(standing), cut = try XCTUnwrap(alone)
        XCTAssertEqual([whole.width, whole.height, cut.width, cut.height], [360, 360, 360, 360])
        XCTAssertEqual(try Self.cornerAlpha(whole), 255)
        XCTAssertEqual(try Self.cornerAlpha(cut), 0)
    }

    private static func cornerAlpha(_ picture: CGImage) throws -> UInt8 {
        var pixel = [UInt8](repeating: 0, count: 4)
        try pixel.withUnsafeMutableBytes { bytes in
            let c = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            // The picture's top left corner falls on the one pixel.
            c.draw(picture, in: CGRect(x: 0, y: 1 - picture.height, width: picture.width, height: picture.height))
        }
        return pixel[3]
    }
}
