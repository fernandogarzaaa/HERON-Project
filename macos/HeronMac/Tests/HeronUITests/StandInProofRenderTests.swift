import XCTest
import SwiftUI
import HeronCore
@testable import HeronUI

/// Writes PNGs of "How well I know you" when `HERON_PROOF_DIR` names a folder. Without it the test skips:
/// it asserts only that the picture was drawn.
@MainActor
final class StandInProofRenderTests: XCTestCase {
    private nonisolated static let off = Data(#"{"on":false,"daily":100,"left_today":100,"answered":81,"to_guess":84,"calls":9,"dollars":0.041,"has_guesses":false,"waiting":0,"before":0,"score":{"total":0,"right":0,"yes":0,"yes_right":0,"no":0,"no_right":0,"verdict":"early"},"kinds":[],"guesses":[],"note":null}"#.utf8)

    private nonisolated static let scored = Data(#"{"on":true,"daily":100,"left_today":16,"answered":81,"to_guess":12,"calls":2,"dollars":0.008,"has_guesses":true,"waiting":3,"before":9,"score":{"total":69,"right":60,"yes":52,"yes_right":49,"no":17,"no_right":11,"verdict":"better"},"kinds":[{"kind":"Commands","last":20,"right":18,"no":5,"no_right":4},{"kind":"Suggestions","last":20,"right":15,"no":8,"no_right":4},{"kind":"Files","last":9,"right":9,"no":0,"no_right":0}],"guesses":[{"id":"step-9","kind":"Commands","title":"Run a command: git push origin main","asked":1795003000,"outside":false,"answer":false,"guess":true,"sure":72,"why":"You usually let it push after the tests pass.","before":true},{"id":"card-4","kind":"Suggestions","title":"Write back to the newsletter about the spring offer, and ask them to change the address that the invoices for the workshop go to","asked":1795002000,"outside":true,"answer":false,"guess":true,"sure":55,"why":"","before":false},{"id":"step-7","kind":"Files","title":"Write a file: notes/plan.md","asked":1795001000,"outside":false,"answer":true,"guess":true,"sure":95,"why":"You always allow notes.","before":false}],"note":null}"#.utf8)

    func test_renderTheStatesOfThePage() async throws {
        guard let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty else { throw XCTSkip("HERON_PROOF_DIR is not set") }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, data, all) in [("off", Self.off, false), ("scored", Self.scored, false), ("scored-all", Self.scored, true)] {
            let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"))
            client.interceptStandIn { _ in data }
            let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
            await model.standIn.load()
            await model.memory.load()
            model.standIn.showsAll = all
            model.standIn.isOpen = true
            for dark in [false, true] {
                try write(StandInView(model: model), "stand-in-\(name)-\(dark ? "dark" : "light")", size: CGSize(width: 760, height: 1100), dark: dark, to: dir)
            }
            try write(StandInView(model: model).environment(\.dynamicTypeSize, .accessibility1), "stand-in-\(name)-narrow-large", size: CGSize(width: 520, height: 1300), dark: false, to: dir)
            model.standIn.isOpen = false
            if name == "off" { try write(MemoryView(model: model), "memory-with-link", size: CGSize(width: 760, height: 700), dark: false, to: dir) }
        }
    }

    private func write<V: View>(_ view: V, _ name: String, size: CGSize, dark: Bool, to dir: URL) throws {
        let theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: dark)
        let content = view
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.heronTheme, theme)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .background(theme.window)
        let png = try Snapshot.pngData(try Snapshot.renderHosted(content, size: size, dark: dark))
        XCTAssertGreaterThan(png.count, 2_000, "\(name) drew something")
        try png.write(to: dir.appendingPathComponent("\(name).png"))
    }
}
