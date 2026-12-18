import XCTest
import SwiftUI
import AppKit
import HeronCore
@testable import HeronUI

@MainActor final class SchedulesLayoutTests: XCTestCase {
    private func height<V: View>(_ view: V) -> CGFloat {
        let theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: false)
        let host = NSHostingView(rootView: view.environment(\.heronTheme, theme).frame(width: 700))
        return host.fittingSize.height
    }
    // C19: "Event trigger…" and "Recipes…" take their own row. As an overlay they add no height and sit on the content.
    func testScheduleActionsTakeTheirOwnRowAboveTheContent() async {
        let model = AppModel(client: PreviewCoreClient(), preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        await model.schedules.load()
        let view = SchedulesView(model: model)
        let whole = height(view), contentOnly = height(view.content)
        XCTAssertGreaterThanOrEqual(whole - contentOnly, 28, "whole \(whole), content \(contentOnly)")
    }
}
