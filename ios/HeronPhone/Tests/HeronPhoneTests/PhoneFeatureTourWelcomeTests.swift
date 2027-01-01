#if os(iOS)
import SwiftUI
import UIKit
import XCTest
@testable import HeronPhone

@MainActor
final class PhoneFeatureTourWelcomeTests: XCTestCase {
    func testWelcomeControlsCanScrollIntoViewAtTheLargestTextSize() throws {
        let suite = "welcome-\(UUID().uuidString)"
        let settings = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { settings.removePersistentDomain(forName: suite) }
        let reach = PhoneReach(data: NoPhoneData(), places: PlaceJobs(), settings: settings)
        let model = PhoneModel(vault: MemoryVault(), settings: settings, reach: reach)
        let view = PairView(model: model).dynamicTypeSize(.accessibility5).frame(width: 320, height: 568)
        let host = UIHostingController(rootView: view)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 568))
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        window.rootViewController = host
        window.isHidden = false
        window.layoutIfNeeded()
        host.view.layoutIfNeeded()

        func controlsCanScroll(_ view: UIView) -> Bool {
            if let scroll = view as? UIScrollView, scroll.bounds.width >= 250,
               scroll.isScrollEnabled, scroll.contentSize.height > scroll.bounds.height { return true }
            return view.subviews.contains(where: controlsCanScroll)
        }
        XCTAssertTrue(controlsCanScroll(host.view), "The welcome text and buttons exceed one screen at this size.")
        XCTAssertNil(model.chosen)
    }
}
#endif
