import XCTest
import SwiftUI
import HeronCore
@testable import HeronUI

/// The sidebar's list ends where the status lines begin, so a page name is never drawn through them.
@MainActor
final class SidebarLayoutTests: XCTestCase {
    func testTheListStopsAboveTheStatusLinesAndBelowTheName() async throws {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"),
                                       now: Date(timeIntervalSince1970: 1_795_003_200))
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        await model.refreshState()
        // Shorter than the list of pages, like a small window.
        let size = CGSize(width: 260, height: 600)
        let theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: false)
        let view = SidebarView(model: model).environment(\.heronTheme, theme).frame(width: size.width, height: size.height)
        let hosted = Snapshot.makeHosted(view, size: size)
        Snapshot.settle(hosted.view)
        let list = try XCTUnwrap(scrollViews(in: hosted.view).max { $0.frame.height < $1.frame.height }, "the sidebar has no list")
        let frame = list.convert(list.bounds, to: hosted.view)
        XCTAssertGreaterThan(frame.height, 300, "the list keeps most of the sidebar")
        XCTAssertGreaterThan(frame.minY, 40, "the list leaves room at one end for a bar")
        XCTAssertGreaterThan(size.height - frame.maxY, 40, "the list leaves room at the other end for a bar")
        withExtendedLifetime(hosted) {}
    }

    private func scrollViews(in view: NSView) -> [NSScrollView] {
        if let scroll = view as? NSScrollView { return [scroll] }
        return view.subviews.flatMap { scrollViews(in: $0) }
    }
}
