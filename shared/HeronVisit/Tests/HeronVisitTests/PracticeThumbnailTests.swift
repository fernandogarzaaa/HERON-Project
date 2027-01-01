#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import HeronAvatar
import HeronVisit
import XCTest

final class PracticeThumbnailTests: XCTestCase {
    @MainActor
    func testChooseAPartnerUsesTheStudioPortraits() {
        var look = AgentLook()
        for body in ["fox", "bear", "owl", "frog", "person", "dragon"] {
            look.body = body
            XCTAssertNotNil(PracticePartnerStage.portrait(for: look), body)
        }
    }

    @MainActor
    func testOtherPartnersKeepTheirUsualPortraits() {
        for body in AgentLook.bodies + ["unknown"] where !["fox", "bear", "owl", "frog", "person", "dragon"].contains(body) {
            var look = AgentLook()
            look.body = body
            XCTAssertNil(PracticePartnerStage.portrait(for: look), body)
        }
    }
}
#endif
