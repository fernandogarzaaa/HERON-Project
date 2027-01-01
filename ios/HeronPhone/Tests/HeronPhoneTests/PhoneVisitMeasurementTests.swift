#if os(iOS) && canImport(RealityKit)
import HeronVisit
import RealityKit
import UIKit
import XCTest
@testable import HeronPhone

final class PhoneVisitMeasurementTests: XCTestCase {
    @MainActor
    func testLakesideCanvas() async throws {
        try VisitMeasurement.requireOptIn()
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        let window: UIWindow
        if let scene {
            window = UIWindow(windowScene: scene)
        } else {
            // A standalone XCTest process can have no connected scene.
            window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        }
        window.isUserInteractionEnabled = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
            window.windowScene = nil
        }

        let place = VisitMeasurement.place
        let start = VisitMeasurement.nowMS()
        let canvas = RealityVisitCanvas(visit: place, wardrobe: StageWardrobe(), night: false,
                                        still: false, typing: false, sheet: false, tapped: {})
        let buildMS = VisitMeasurement.nowMS() - start
        let view = try XCTUnwrap(canvas.subviews.compactMap { $0 as? ARView }.first)
        XCTAssertNotNil(view.renderCallbacks.postProcess)
        canvas.frame = window.bounds
        let controller = UIViewController()
        controller.view = canvas
        window.rootViewController = controller
        window.isHidden = false
        window.layoutIfNeeded()
        canvas.layoutIfNeeded()
        try await VisitMeasurement.canvas(view, buildMS: buildMS, screenHz: scene?.screen.maximumFramesPerSecond) {
            canvas.show(visit: place, wardrobe: $0, night: false, still: false, typing: false, sheet: false)
        }
        try VisitMeasurement.animateCopy(in: view)
    }
}
#endif
