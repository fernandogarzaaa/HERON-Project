@testable import HeronGlance
import HeronPush
import XCTest
@testable import HeronPhone

/// What the card on the Lock Screen may say, and who may change it.
@MainActor
final class CardTests: XCTestCase {
    /// Sealed as the computer does it (src/server/phone_card.rs): nonce, ciphertext and tag.
    private let box = "AAECAwQFBgcICQoLkXPsrU4kQ4v4dBa/4u/lFqQU5tb0fluGRS4B2mbrkK0/vzv+/a85TsIvhaR56LRveoBIP8aishwqaFSLuNSHHo4fF1pIFhJYG3qFpcmxIZLmibotSreP74lSTcR2QNWvFWJocnSIOkZzPWIRHoPJ8sWEeBz4KsQ5woXqv8mH89eNdUzxZ1GGPawBpbw="
    private let key = Data(repeating: 9, count: 32)
    private let sealed = Date(timeIntervalSince1970: 1_798_129_800)

    func testOnlyTheCardsOwnKeyOpensWhatTheComputerSends() {
        XCTAssertEqual(WorkCard.open(box, key: key, computer: "mac-1", now: sealed), WorkCard(working: 2, waiting: 1, who: "Willow", title: "Fix the menu"))
        XCTAssertNil(WorkCard.open(box, key: Data(repeating: 1, count: 32), computer: "mac-1", now: sealed))
        XCTAssertNil(WorkCard.open(box, key: key, computer: "mac-2", now: sealed), "one computer can't speak for another")
        XCTAssertNil(WorkCard.open("bm90IGEgYm94", key: key, computer: "mac-1", now: sealed))
        XCTAssertNil(PushNote.open(box, keys: ["mac-1": key]), "a card can't pass for a notification")
    }

    func testAnOldBoxSaysNothingAboutNow() {
        XCTAssertNotNil(WorkCard.open(box, key: key, computer: "mac-1", now: sealed.addingTimeInterval(3_500)))
        XCTAssertNil(WorkCard.open(box, key: key, computer: "mac-1", now: sealed.addingTimeInterval(3_700)))
        XCTAssertNotNil(WorkCard.open(box, key: key, computer: "mac-1", now: sealed.addingTimeInterval(-60)), "clocks differ a little")
        XCTAssertNil(WorkCard.open(box, key: key, computer: "mac-1", now: sealed.addingTimeInterval(-3_700)))
    }

    #if os(iOS)
    func testTheCardShowsOnlyWhatItsOwnKeySealed() throws {
        let about = WorkActivity(computer: "mac-1"), card = WorkCard(working: 1, waiting: 0, who: "Willow", title: "Fix the menu")
        XCTAssertEqual(about.card(about.state(card)), card)
        XCTAssertNil(WorkActivity(computer: "mac-1").card(about.state(card)), "another card's key")
        let plain = try JSONDecoder().decode(WorkActivity.ContentState.self, from: Data(#"{"card":{"working":1,"waiting":0,"over":false,"who":"Made up"}}"#.utf8))
        XCTAssertNil(about.card(plain), "words that nobody sealed")
    }
    #endif

    func testTheWordsSayWhatIsGoingOn() {
        XCTAssertEqual(WorkCard(working: 1, waiting: 0).headline, "1 agent is working")
        XCTAssertEqual(WorkCard(working: 3, waiting: 0, who: "Reed").headline, "Reed and 2 more are working")
        XCTAssertEqual(WorkCard(working: 2, waiting: 1).headline, "1 needs you")
        XCTAssertEqual(WorkCard(working: 2, waiting: 1).line, "2 working")
        XCTAssertEqual(WorkCard(working: 0, waiting: 1, who: "Willow", title: "Fix the menu").headline, "Willow needs you")
        XCTAssertTrue(WorkCard(working: 0, waiting: 0).over)
    }

    /// The demo's agents and question, at a computer that is really paired.
    func testItNamesNobodyUnlessAllowedAndNeverSaysWhatIsAsked() async throws {
        let one = Computer(id: "one", name: "Mac", hosts: ["mac.local"], port: 7879, fingerprint: "A", key: "k")
        let demo = DemoLink()
        let model = PhoneModel(vault: MemoryVault([one]), connect: { _ in demo })
        XCTAssertNil(model.workCard(names: true), "nothing before the computer said it")
        await model.refresh()
        let bare = try XCTUnwrap(model.workCard(names: false)), named = try XCTUnwrap(model.workCard(names: true))
        XCTAssertEqual([bare.working, bare.waiting], [named.working, named.waiting])
        XCTAssertNil(bare.who)
        XCTAssertNil(bare.title)
        XCTAssertEqual([named.who, named.title], ["Willow", "Make the pictures smaller"])
        let need = try XCTUnwrap(model.needs.first), kept = String(decoding: try JSONEncoder().encode(named), as: UTF8.self)
        for secret in [need.summary, need.detail] + model.workers.compactMap(\.detail) where !secret.isEmpty { XCTAssertFalse(kept.contains(secret), secret) }
        model.choose(PhoneModel.demoID)
        await model.refresh()
        XCTAssertNil(model.workCard(names: true), "made-up work is not shown")
    }

    func testTheComputerHearsOfACardOnlyOnceThisPhoneIsKnownToTheRelay() async {
        let one = Computer(id: "one", name: "Mac", hosts: ["mac.local"], port: 7879, fingerprint: "A", key: "k")
        let model = PhoneModel(vault: MemoryVault([one]), registerCard: { _, _, _ in XCTFail("no address yet"); return "" }, connect: { _ in DemoLink() })
        let told = await model.followCard(token: "ab", key: key, names: false)
        XCTAssertNil(told)
    }
}
