import XCTest
import SwiftUI
import HeronCore
@testable import HeronUI

/// Writes PNGs of Settings, Connections, Microsoft apps for a reviewer, when `HERON_PROOF_DIR` names a folder.
/// Without it the test skips.
@MainActor
final class MicrosoftProofRenderTests: XCTestCase {
    private func write<V: View>(_ view: V, _ name: String, size: CGSize, dark: Bool = false, to dir: URL) throws {
        let theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: dark)
        let content = view
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.heronTheme, theme)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .background(theme.window)
        let image = try Snapshot.renderHosted(content, size: size, dark: dark)
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        XCTAssertGreaterThan(png.count, 2_000, "\(name) drew something")
        try png.write(to: dir.appendingPathComponent("\(name).png"))
    }

    private nonisolated static func list(ready: Bool, accounts: String) -> Data {
        Data(#"""
        {"client_ready":\#(ready),"max_accounts":5,"parts":[
         {"id":"chats","title":"Teams chats","about":"Read and search your chats, and send a message after your yes.","work_only":true,"approval":"usually","permissions":[]},
         {"id":"channels","title":"Teams channels","about":"Read and search the channels of your teams, and post after your yes.","work_only":true,"approval":"always","permissions":[]},
         {"id":"files","title":"OneDrive","about":"Find and read your own files.","work_only":false,"approval":"rarely","permissions":[]},
         {"id":"shared_files","title":"SharePoint and shared files","about":"Find and read files on your team sites and files others shared with you.","work_only":true,"approval":"usually","permissions":[]},
         {"id":"calendar","title":"Outlook calendar","about":"Read your calendar, and add an event after your yes.","work_only":false,"approval":"usually","permissions":[]},
         {"id":"tasks","title":"To Do","about":"Read your lists, and add or tick off a task after your yes.","work_only":false,"approval":"usually","permissions":[]},
         {"id":"notes","title":"OneNote","about":"Find and read your notes, and add a page after your yes.","work_only":false,"approval":"rarely","permissions":[]}],
         "accounts":[\#(accounts)]}
        """#.utf8)
    }

    func test_renderTheMicrosoftApps() async throws {
        guard let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty else { throw XCTSkip("HERON_PROOF_DIR is not set") }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let client = PreviewCoreClient()
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        await model.settings.load()
        let section = MicrosoftSection(store: model.microsoft, settings: model.settings).padding(24)

        client.interceptMicrosoft { _ in Self.list(ready: false, accounts: "") }
        await model.microsoft.load()
        try write(section, "1-not-set-up", size: CGSize(width: 680, height: 260), to: dir)
        client.interceptMicrosoft { _ in Self.list(ready: true, accounts: "") }
        await model.microsoft.load()
        try write(section, "2-no-account", size: CGSize(width: 680, height: 240), to: dir)
        let two = #"{"id":"a","label":"sam@northwind.example","personal":false,"parts":["chats","calendar"],"look":true,"notice":true,"signed_out":false},{"id":"b","label":"sam@outlook.example","personal":true,"parts":["files","tasks"],"look":false,"notice":false,"signed_out":true}"#
        client.interceptMicrosoft { _ in Self.list(ready: true, accounts: two) }
        await model.microsoft.load()
        for dark in [false, true] {
            try write(section, dark ? "4-work-and-personal-dark" : "3-work-and-personal", size: CGSize(width: 680, height: 560), dark: dark, to: dir)
        }
        try write(MicrosoftPartsSheet(store: model.microsoft, account: nil) { _, _ in }, "5-pick-apps-work", size: CGSize(width: 480, height: 640), to: dir)
        try write(MicrosoftPartsSheet(store: model.microsoft, account: model.microsoft.list.accounts[1]) { _, _ in }, "6-pick-apps-personal", size: CGSize(width: 480, height: 440), to: dir)

        client.interceptMicrosoft { request in
            switch request {
            case .signIn: return Data(#"{"attempt":"x","authorization_url":"https://login.example/a","admin_message":"Hello"}"#.utf8)
            case .attempt: return Data(#"{"status":"failed","needs_admin":true,"message":"Your organization wants an administrator to approve Heron first. In Heron, under Settings, Connections, Microsoft apps, press \"Copy message for your administrator\" and send it to them. Connect again once they have approved it."}"#.utf8)
            default: return Self.list(ready: true, accounts: "")
            }
        }
        model.microsoft.pollInterval = .milliseconds(1)
        await model.microsoft.signIn(parts: ["chats"]) { _ in true }.value
        try write(section, "7-needs-an-administrator", size: CGSize(width: 680, height: 340), to: dir)
    }
}
