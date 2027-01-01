import XCTest
@testable import HeronPhone

final class BotAdditionTests: TeamPhoneTestCase {
    func testSettingsRetryReplacesTheFailureWithTheCurrentPersona() async {
        let link = TeamLink()
        let model = phone(link)
        await link.rejectNextSettingsRead()
        await model.loadComputerSettings()
        XCTAssertEqual(model.computerSettingsProblem, "Settings unavailable")
        XCTAssertNil(model.computerSettings)
        await model.loadComputerSettings()
        XCTAssertNil(model.computerSettingsProblem)
        XCTAssertEqual(model.computerSettings?.persona.name, "Pip")
    }

    func testFailedRenameKeepsPersonalityAndSuccessfulRetryClearsTheError() async {
        let model = PhoneModel(vault: MemoryVault(), settings: settings)
        model.choose(PhoneModel.demoID)
        await model.loadComputerSettings()
        let before = model.computerSettings?.persona
        for invalid in ["   ", "WILLOW", "Pie\nShop", "P\u{200B}ip", String(repeating: "e\u{301}", count: 21)] {
            let saved = await model.saveComputerSettings(.init(name: invalid, personality: "Changed"))
            XCTAssertFalse(saved)
            XCTAssertNotNil(model.computerSettingsProblem)
            XCTAssertEqual(model.computerSettings?.persona, before)
        }
        let valid = String(repeating: "e\u{301}", count: 20)
        let retried = await model.saveComputerSettings(.init(name: valid))
        XCTAssertTrue(retried)
        XCTAssertNil(model.computerSettingsProblem)
        XCTAssertEqual(model.name(of: "heron"), valid)
    }

    func testStarterAvoidsTheMainNameAndExistingTeammatesButKeepsManualNames() async {
        let model = phone(TeamLink())
        await model.take(HeronEvent("office_changed"))
        XCTAssertEqual(model.starterName(current: "", userEdited: false, defaultName: "PIP", fallback: "Writer"), "PIP 3")
        XCTAssertEqual(model.starterName(current: "My draft", userEdited: true, defaultName: "PIP", fallback: "Writer"), "My draft")
        XCTAssertEqual(model.starterName(current: "", userEdited: false, defaultName: "  ", fallback: "Scout"), "Scout")
    }

    func testOfficeReplyKeepsOtherTeammatesAfterConcurrentSettingsLoad() async {
        let link = TeamLink()
        let model = phone(link)
        await link.before(.workers) {
            await link.rename("Robin")
            await model.loadComputerSettings()
        }
        await model.take(HeronEvent("office_changed"))
        XCTAssertEqual(model.workers.map(\.name), ["Robin", "Pip 2"])
        XCTAssertEqual(model.callable.map(\.name), ["Robin", "Pip 2"])
    }

    func testEmptyTemplateResultsHaveTheirOwnState() async {
        let model = phone(TeamLink())
        _ = await model.starters(quietly: true)
        XCTAssertEqual(model.startersProblem, "Templates unavailable")
        XCTAssertNil(model.problem)
        _ = await model.starters()
        XCTAssertNil(model.startersProblem)
        model.problem = "A different task failed."
        let empty = await model.starters()
        XCTAssertTrue(empty.isEmpty)
        XCTAssertNil(model.startersProblem)
    }

    func testRetryAfterModelFailureOnlyUpdatesTheCreatedBot() async {
        let link = TeamLink()
        let model = phone(link)
        let bot = BotDraft(name: "Quill", starter: "writer")
        let addition = BotAddition(model: model, draft: bot, pick: pick)
        let first = await addition.save()
        XCTAssertNil(first)
        XCTAssertEqual(addition.createdID, "quill")
        XCTAssertTrue(addition.canRetry)
        XCTAssertEqual(model.problem, "Model unavailable")
        let retry = await addition.save()
        XCTAssertEqual(retry, "quill")
        XCTAssertFalse(addition.canRetry)
        XCTAssertNil(model.problem)
        _ = await addition.save()
        let requests = await link.requests()
        XCTAssertEqual(requests.drafts, [bot])
        XCTAssertEqual(requests.bots, ["quill", "quill"])
        XCTAssertEqual(requests.picks, [pick, pick])
    }

    func testDefaultModelNeedsNoExtraWriteAndATapDuringSaveCannotCreateTwice() async {
        let link = TeamLink()
        let model = phone(link)
        let bot = BotDraft(name: "Quill")
        let addition = BotAddition(model: model, draft: bot, pick: ModelPick())
        await link.before(.workers) { _ = await addition.save() }
        let saved = await addition.save()
        XCTAssertEqual(saved, "quill")
        let requests = await link.requests()
        XCTAssertEqual(requests.drafts, [bot])
        XCTAssertTrue(requests.picks.isEmpty)
    }

    func testChangingComputersDuringWorkerRefreshCannotSendTheModelToTheNewMac() async {
        let link = TeamLink(), other = TeamLink()
        let second = Computer(id: "next", name: "Next", hosts: [], port: 7879, fingerprint: "B", key: "test")
        let model = PhoneModel(vault: MemoryVault([mac, second]), settings: settings, connect: { $0.id == "mac" ? link : other })
        let addition = BotAddition(model: model, draft: .init(name: "Quill"), pick: pick)
        await link.before(.workers) { await model.choose("next") }
        let saved = await addition.save()
        XCTAssertNil(saved)
        XCTAssertNil(addition.createdID)
        let oldRequests = await link.requests(), newRequests = await other.requests()
        XCTAssertEqual(oldRequests.drafts.count, 1)
        XCTAssertTrue(oldRequests.picks.isEmpty)
        XCTAssertTrue(newRequests.drafts.isEmpty)
        XCTAssertTrue(newRequests.picks.isEmpty)
        XCTAssertTrue(model.workers.isEmpty)
    }

    func testRetryAfterRePairDoesNotApplyAnOldPickToAnUnrelatedBotWithTheSameID() async throws {
        let link = TeamLink(), replacement = TeamLink()
        let model = PhoneModel(vault: MemoryVault([mac]), settings: settings, connect: { $0.name == "Mac" ? link : replacement })
        let addition = BotAddition(model: model, draft: .init(name: "Quill"), pick: pick)
        _ = await addition.save()
        XCTAssertEqual(addition.createdID, "quill")
        var paired = mac
        paired.name = "Repaired"
        try model.keep(paired)
        XCTAssertFalse(addition.canRetry)
        let saved = await addition.save()
        XCTAssertNil(saved)
        XCTAssertNil(model.problem)
        let old = await link.requests(), new = await replacement.requests()
        XCTAssertEqual(old.picks, [pick])
        XCTAssertTrue(new.picks.isEmpty)
        XCTAssertTrue(new.drafts.isEmpty)
    }
}
