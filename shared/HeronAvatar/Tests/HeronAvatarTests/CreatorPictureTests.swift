import XCTest
@testable import HeronAvatar

final class CreatorPictureTests: XCTestCase {
    func testChoicesThatChangeTheHeadShowAPicture() {
        XCTAssertEqual(CreatorPart.allCases.filter(\.showsPictures), [.body, .hair, .face, .wear, .hat, .glasses])
    }

    func testAPictureShowsTheLookWithOnlyThatChoiceChanged() {
        var look = AgentLook()
        look.body = "heron"
        let tried = CreatorPart.body.trying("frog", on: look)
        XCTAssertEqual(tried.body, "frog")
        look.body = "frog"
        XCTAssertEqual(tried, look)
    }
}
