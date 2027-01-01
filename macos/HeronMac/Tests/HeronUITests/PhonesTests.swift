import AppKit
import CoreImage
import SwiftUI
import XCTest
@testable import HeronCore
@testable import HeronUI

@MainActor
final class PhonesTests: XCTestCase {
    /// A core whose list of phones grows when a phone scans the code.
    private final class Core: @unchecked Sendable {
        var names: [String] = ["Old phone"]
        var asked: [PhoneRequest] = []
        var until = 100
        var approving = "off"
        func answer(_ request: PhoneRequest) throws -> Data {
            asked.append(request)
            if request == .startPairing { return Data(#"{"link":"heron://pair?v=1","until":\#(until)}"#.utf8) }
            if case .confirm(_, let digits) = request {
                guard digits == "012345" else { throw CoreError.failed("Those are not the numbers on the iPhone.") }
                approving = "on"
            }
            if case .stopApproving = request { approving = "off" }
            let phones = names.map { #"{"id":"\#($0)","name":"\#($0)","added":1,"last_seen":2,"approving":"\#(approving)"}"# }.joined(separator: ",")
            return Data(#"{"on":true,"port":7879,"fingerprint":"AB","hosts":["mac.local","100.101.2.3"],"pairing":true,"problem":null,"phones":[\#(phones)]}"#.utf8)
        }
    }

    private func store() -> (PhonesStore, Core) {
        let core = Core(), client = PreviewCoreClient()
        client.interceptPhones { try core.answer($0) }
        return (PhonesStore(client: client), core)
    }

    func test_theCodeGoesAwayWhenAPhoneComesIn() async {
        let (store, core) = store()
        await store.pair()
        XCTAssertEqual(store.code?.link, "heron://pair?v=1")
        XCTAssertNil(store.added)
        core.names.append("New phone")
        await store.waitForPhone(every: .milliseconds(1)) { Date(timeIntervalSince1970: 50) }
        XCTAssertNil(store.code)
        XCTAssertEqual(store.added?.name, "New phone")
        XCTAssertNil(store.error)
    }

    func test_anOldCodeIsTakenDown() async {
        let (store, _) = store()
        await store.pair()
        await store.waitForPhone(every: .milliseconds(1)) { Date(timeIntervalSince1970: 100) }
        XCTAssertNil(store.code)
        XCTAssertNil(store.added)
        XCTAssertNotNil(store.error)
    }

    func test_removingAsksTheCoreForThatPhone() async throws {
        let (store, core) = store()
        await store.load()
        await store.remove(try XCTUnwrap(store.listing?.phones.first))
        XCTAssertEqual(core.asked, [.list, .remove(id: "Old phone"), .list])
        XCTAssertEqual(PhoneRequest.remove(id: "a/b").wire.path, "/phones/a%2Fb")
        XCTAssertEqual(store.listing?.reachableFromAway, true)
    }

    func test_thePhonesNumbersAreConfirmedHereAndItCanBeSwitchedOff() async throws {
        let (store, core) = store()
        core.approving = "waiting"
        await store.load()
        let phone = try XCTUnwrap(store.listing?.phones.first)
        XCTAssertEqual(phone.approving, .waiting)
        let wrong = await store.confirm(phone, digits: "999999")
        XCTAssertFalse(wrong)
        XCTAssertNotNil(store.error)
        XCTAssertEqual(store.listing?.phones.first?.approving, .waiting)
        let right = await store.confirm(phone, digits: "012345")
        XCTAssertTrue(right)
        XCTAssertNil(store.error)
        XCTAssertEqual(store.listing?.phones.first?.approving, .on)
        await store.stopApproving(phone)
        XCTAssertEqual(store.listing?.phones.first?.approving, .off)
        let sent = PhoneRequest.confirm(id: "a/b", digits: "012345").wire
        XCTAssertEqual([sent.method, sent.path], ["POST", "/phones/a%2Fb/approving"])
        XCTAssertEqual(sent.body, ["digits": .text("012345")])
        XCTAssertEqual(PhoneRequest.stopApproving(id: "a").wire.body, ["on": .flag(false)])
    }

    func test_aPhoneThatTakesNoNotificationsIsKnown() throws {
        func phone(_ rest: String) throws -> PairedPhone { try CoreWire.decode(PairedPhone.self, Data(#"{"id":"a","name":"a","added":1,"last_seen":2\#(rest)}"#.utf8)) }
        XCTAssertEqual(try phone(#","notified":false"#).notified, false)
        XCTAssertEqual(try phone(#","notified":true"#).notified, true)
        XCTAssertNil(try phone("").notified)
    }

    func test_theWayInFromAwayIsSaidOnlyWhenSomethingIsWrongWithIt() throws {
        func note(_ relay: String) throws -> String? {
            try CoreWire.decode(PhoneListing.self, Data(#"{"phones":[],"problem":null,"hosts":["mac.local"],"relay":\#(relay)}"#.utf8)).awayNote
        }
        XCTAssertNil(try note(#"{"host":"relay.example","on":true,"problem":null,"full_until":null}"#))
        let full = try note(#"{"host":"relay.example","on":false,"problem":null,"full_until":1798243200}"#)
        XCTAssertTrue(try XCTUnwrap(full).contains(Date(timeIntervalSince1970: 1_798_243_200).formatted(date: .omitted, time: .shortened)))
        XCTAssertTrue(try XCTUnwrap(note(#"{"host":"relay.example","on":false,"problem":"no","full_until":null}"#)).contains("keeps trying"))
        XCTAssertTrue(try XCTUnwrap(note(#"{"host":null,"on":false,"problem":null,"full_until":null}"#)).contains("Tailscale"))
        XCTAssertTrue(try XCTUnwrap(note("null")).contains("Tailscale"), "an older core")
    }

    func test_thePictureReadsAsTheLink() throws {
        let link = "heron://pair?v=1&h=mac.local&p=7879&f=\(String(repeating: "AB", count: 32))&c=\(String(repeating: "c", count: 64))"
        let filter = CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": Data(link.utf8), "inputCorrectionLevel": "M"])
        let image = try XCTUnwrap(filter?.outputImage).transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let read = CIDetector(ofType: CIDetectorTypeQRCode, context: nil)?.features(in: image).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        XCTAssertEqual(read, [link])
        XCTAssertNotNil(PhoneTab.picture(of: link))
    }

    /// PNGs for a reviewer, when `HERON_PROOF_DIR` names a folder.
    func test_renderTheScreen() async throws {
        guard let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty else { throw XCTSkip("HERON_PROOF_DIR is not set") }
        let dir = URL(fileURLWithPath: path, isDirectory: true), size = CGSize(width: 780, height: 560)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let core = Core(), client = PreviewCoreClient()
        core.until = Int(Date.now.timeIntervalSince1970) + 300
        client.interceptPhones { try core.answer($0) }
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        for (name, dark) in [("list", false), ("numbers", false), ("code", true)] {
            core.approving = name == "numbers" ? "waiting" : "on"
            await model.phones.load()
            if name == "code" { await model.phones.pair() }
            let theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: dark)
            let content = SettingsTabContent(model: model, tab: .phone)
                .environment(\.colorScheme, dark ? .dark : .light)
                .environment(\.heronTheme, theme)
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .background(theme.window)
            let rep = NSBitmapImageRep(cgImage: try Snapshot.renderHosted(content, size: size, dark: dark))
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("phone-\(name).png"))
        }
    }
}
