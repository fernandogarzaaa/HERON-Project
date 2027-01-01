import XCTest
import HeronAvatar
@testable import HeronPhone

final class CreatorPairedSaveTests: VisitPhoneTestCase {
    func testRefreshDuringPreflightReturnsTheLatestConflictForThisAgent() async {
        let model = phone()
        var first = AgentLook(), latest = AgentLook(), mine = AgentLook()
        first.hat = "cap"
        latest.hat = "chef"
        mine.hat = "graduate"
        await link.setLook(first, agent: "juno")
        await link.before(.looks) { [link, latest] in
            await link.setLook(latest, agent: "juno")
            await model.refreshCreator()
        }

        let result = await model.saveCreator(mine, agent: "juno", expected: AgentLook(), selection: model.visitSelection)
        XCTAssertEqual(result, .changed(latest))
        XCTAssertEqual(model.look(of: "juno"), latest)
        XCTAssertEqual(model.look(of: "heron"), AgentLook())
        let sent = await link.outfits
        XCTAssertTrue(sent.isEmpty)

        let retry = await model.saveCreator(mine, agent: "juno", expected: latest, selection: model.visitSelection)
        XCTAssertEqual(retry, .saved(mine))
        let retried = await link.outfits
        XCTAssertEqual(retried, [mine])
    }

    func testSecondEditDuringConflictReadWinsOverTheEarlierReply() async {
        let model = phone()
        var first = AgentLook(), latest = AgentLook(), mine = AgentLook()
        first.wear = "cape"
        latest.wear = "tie"
        mine.wear = "backpack"
        await link.before(.wear) { [link, first, latest] in
            await link.setLook(first)
            await link.before(.looks) {
                await link.setLook(latest)
                await model.refreshCreator()
            }
        }

        let result = await model.saveCreator(mine, agent: "heron", expected: AgentLook(), selection: model.visitSelection)
        XCTAssertEqual(result, .changed(latest))
        XCTAssertEqual(model.look(of: "heron"), latest)
        XCTAssertEqual(phone().look(of: "heron"), latest)
        let sent = await link.outfits
        XCTAssertEqual(sent, [mine])
        XCTAssertNil(model.visitRetry.outfit)
    }

    func testOwnEchoAndAnotherAgentsChangeStillConfirmTheSave() async {
        let model = phone()
        var mine = AgentLook(), other = AgentLook()
        mine.desk = "lamp"
        other.desk = "duck"
        await link.before(.wear) { [link, other] in
            await link.setLook(other, agent: "juno")
            await model.refreshCreator()
        }

        let result = await model.saveCreator(mine, agent: "heron", expected: AgentLook(), selection: model.visitSelection)
        XCTAssertEqual(result, .saved(mine))
        XCTAssertEqual(model.look(of: "heron"), mine)
        XCTAssertEqual(model.look(of: "juno"), other)
        let sent = await link.outfits
        XCTAssertEqual(sent, [mine])
    }

    func testNewerEditDuringTheOwnEchoRefreshReturnsAConflict() async {
        let model = phone()
        var mine = AgentLook(), latest = AgentLook()
        mine.hat = "cap"
        latest.hat = "beanie"
        await link.before(.wear) { [link, latest] in
            await model.refreshCreator()
            await link.before(.looks) {
                await link.setLook(latest)
                await model.refreshCreator()
            }
        }

        let result = await model.saveCreator(mine, agent: "heron", expected: AgentLook(), selection: model.visitSelection)
        XCTAssertEqual(result, .changed(latest))
        XCTAssertEqual(model.look(of: "heron"), latest)
        XCTAssertEqual(phone().look(of: "heron"), latest)
        let sent = await link.outfits
        XCTAssertEqual(sent, [mine])
    }
}
