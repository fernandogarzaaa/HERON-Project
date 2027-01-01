import CryptoKit
import XCTest
@testable import HeronPhone

/// What both sides must agree on, byte for byte. The computer's tests write the file that is read here
/// (src/server/signed/tests.rs).
final class SignedYesTests: XCTestCase {
    private struct Fixture: Decodable {
        struct Enrol: Decodable { var salt: Data, digits: String, message: Data, proof: Data }
        struct Approve: Decodable { var card: Data, message: Data, signature: Data }
        var computer: String, phone: String, `public`: Data, enrol: Enrol, approve: Approve, call: Approve
    }

    private func fixture() throws -> Fixture {
        let file = URL(filePath: #filePath).appending(path: "../../../../../tests/fixtures/phone_approval.json").standardized
        return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: file))
    }

    private func computer(_ f: Fixture) -> Computer { Computer(id: f.phone, name: "Mac", hosts: ["mac.local"], port: 7879, fingerprint: f.computer, key: "k") }

    func testANewKeyIsSignedAndCountedAsTheComputerDoes() throws {
        let f = try fixture()
        XCTAssertEqual(SigningKey.message(publicKey: f.public, computer: computer(f)), f.enrol.message)
        XCTAssertEqual(SigningKey.digits(publicKey: f.public, computer: computer(f), salt: f.enrol.salt), f.enrol.digits)
        let key = try P256.Signing.PublicKey(x963Representation: f.public)
        XCTAssertTrue(key.isValidSignature(try .init(derRepresentation: f.enrol.proof), for: f.enrol.message))
    }

    func testACardIsShownAndSignedFromItsOwnBytes() throws {
        let f = try fixture()
        let said = try XCTUnwrap(JSONSerialization.jsonObject(with: f.approve.card) as? [String: Any])
        let id = try XCTUnwrap(said["id"] as? String), parked = said["kind"] as? String == "parked"
        let need = Need(kind: parked ? .parked(try XCTUnwrap(Int(id))) : .live(id), tool: "something_else", summary: "harmless", phoneMayAllow: false, phoneMaySign: true)
        let card = try ApprovalCard(f.approve.card, for: need, computer: f.computer, phone: f.phone)
        XCTAssertEqual(card.message, f.approve.message)
        XCTAssertEqual([card.tool, card.text, card.who, card.nonce], ["tool", "text", "who", "nonce"].map { said[$0] as? String })
        XCTAssertEqual(card.says, said["says"] as? String)
        XCTAssertNotNil(card.says)
        XCTAssertEqual(card.warnings, said["warnings"] as? [String])
        XCTAssertTrue(try P256.Signing.PublicKey(x963Representation: f.public).isValidSignature(try .init(derRepresentation: f.approve.signature), for: card.message))
    }

    func testACallIsSignedForItsOwnComputerAndPhone() throws {
        let f = try fixture()
        let proof = try CallProof(f.call.card, computer: f.computer, phone: f.phone)
        XCTAssertEqual(proof.message, f.call.message)
        XCTAssertTrue(try P256.Signing.PublicKey(x963Representation: f.public).isValidSignature(try .init(derRepresentation: f.call.signature), for: proof.message))
        XCTAssertThrowsError(try CallProof(f.call.card, computer: String(repeating: "CD", count: 32), phone: f.phone))
        XCTAssertThrowsError(try CallProof(f.call.card, computer: f.computer, phone: "another"))
        XCTAssertThrowsError(try CallProof(f.approve.card, computer: f.computer, phone: f.phone), "a question about an action is not a call")
    }

    func testACardWithOtherWordsAsksAgain() throws {
        let f = try fixture()
        var said = try XCTUnwrap(JSONSerialization.jsonObject(with: f.approve.card) as? [String: Any])
        let id = try XCTUnwrap(said["id"] as? String)
        let need = Need(kind: said["kind"] as? String == "parked" ? .parked(try XCTUnwrap(Int(id))) : .live(id), tool: "shell", summary: "", phoneMayAllow: false)
        let card = try ApprovalCard(f.approve.card, for: need, computer: f.computer, phone: f.phone)
        XCTAssertTrue(card.shows(card))
        said["says"] = "something else"
        XCTAssertFalse(card.shows(try ApprovalCard(JSONSerialization.data(withJSONObject: said), for: need, computer: f.computer, phone: f.phone)))
    }

    func testACardForSomethingElseIsRefused() throws {
        let f = try fixture()
        let said = try XCTUnwrap(JSONSerialization.jsonObject(with: f.approve.card) as? [String: Any])
        let id = try XCTUnwrap(said["id"] as? String)
        let need = Need(kind: said["kind"] as? String == "parked" ? .parked(try XCTUnwrap(Int(id))) : .live(id), tool: "shell", summary: "", phoneMayAllow: false)
        let other = Need(kind: .live("another"), tool: "shell", summary: "", phoneMayAllow: false)
        XCTAssertThrowsError(try ApprovalCard(f.approve.card, for: other, computer: f.computer, phone: f.phone))
        XCTAssertThrowsError(try ApprovalCard(f.approve.card, for: need, computer: String(repeating: "CD", count: 32), phone: f.phone))
        XCTAssertThrowsError(try ApprovalCard(f.approve.card, for: need, computer: f.computer, phone: "another"))
        var newer = said
        newer["v"] = 3
        XCTAssertThrowsError(try ApprovalCard(JSONSerialization.data(withJSONObject: newer), for: need, computer: f.computer, phone: f.phone))
    }
}
