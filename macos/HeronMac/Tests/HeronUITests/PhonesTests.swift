import CoreImage
import XCTest
@testable import HeronCore
@testable import HeronUI

@MainActor
final class PhonesTests: XCTestCase {
    /// A core whose list of phones grows when a phone scans the code.
    private final class Core: @unchecked Sendable {
        var names: [String] = ["Old phone"]
        var asked: [PhoneRequest] = []
        func answer(_ request: PhoneRequest) -> Data {
            asked.append(request)
            if request == .startPairing { return Data(#"{"link":"heron://pair?v=1","until":100}"#.utf8) }
            let phones = names.map { #"{"id":"\#($0)","name":"\#($0)","added":1,"last_seen":2}"# }.joined(separator: ",")
            return Data(#"{"on":true,"port":7879,"fingerprint":"AB","hosts":["mac.local","100.101.2.3"],"pairing":true,"problem":null,"phones":[\#(phones)]}"#.utf8)
        }
    }

    private func store() -> (PhonesStore, Core) {
        let core = Core(), client = PreviewCoreClient()
        client.interceptPhones { core.answer($0) }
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

    func test_thePictureReadsAsTheLink() throws {
        let link = "heron://pair?v=1&h=mac.local&p=7879&f=\(String(repeating: "AB", count: 32))&c=\(String(repeating: "c", count: 64))"
        let filter = CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": Data(link.utf8), "inputCorrectionLevel": "M"])
        let image = try XCTUnwrap(filter?.outputImage).transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let read = CIDetector(ofType: CIDetectorTypeQRCode, context: nil)?.features(in: image).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        XCTAssertEqual(read, [link])
        XCTAssertNotNil(PhoneTab.picture(of: link))
    }
}
