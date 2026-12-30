import XCTest
import SwiftUI
import HeronAvatar
@testable import HeronPhone

final class CreatorPhoneTests: VisitPhoneTestCase {
    private func reward(_ model: PhoneModel, for agent: String) async throws -> VisitDraft<AgentLook> {
        let hat = try XCTUnwrap(Hats.of(agent).first)
        await link.setFinished(Finished(total: hat.jobs, byAgent: [agent: hat.jobs]))
        await model.refresh()
        XCTAssertEqual(model.finished.byAgent[agent], hat.jobs)
        let original = model.look(of: agent)
        var next = original
        next.hat = hat.id
        return VisitDraft(selection: model.visitSelection, original: original, choice: next)
    }

    func testEarnedHatCannotOverwriteAnUnseenMacEditAndCanRetryOnTheNewLook() async throws {
        let model = phone()
        let preview = try await reward(model, for: "heron")
        var newer = AgentLook()
        newer.body = "bear"
        newer.outfit = "#224466"
        newer.build = "round"
        await link.setLook(newer)
        let saved = await model.wearEarnedHat(preview, agent: "heron")
        XCTAssertFalse(saved)
        XCTAssertNotNil(model.problem)
        XCTAssertEqual(model.look(of: "heron"), newer)
        XCTAssertEqual(phone().look(of: "heron"), newer)
        let sent = await link.outfits
        XCTAssertTrue(sent.isEmpty)
        let updated = try await reward(model, for: "heron")
        let retried = await model.wearEarnedHat(updated, agent: "heron")
        XCTAssertTrue(retried)
        newer.hat = preview.choice.hat
        let remote = try await link.looks()
        XCTAssertEqual(remote["heron"], newer)
        let confirmed = await link.outfits
        XCTAssertEqual(confirmed, [newer])
        XCTAssertEqual(phone().look(of: "heron"), newer)
        XCTAssertNil(model.problem)
    }

    func testNamedAgentEarnedHatKeepsAMacChangeDuringWrite() async throws {
        let model = phone()
        var original = AgentLook()
        original.body = "person"
        original.skin = "s5"
        await link.setLook(original, agent: "juno")
        let preview = try await reward(model, for: "juno")
        var newer = original
        newer.outfit = "#123456"
        await link.before(.wear) { [link, newer] in await link.setLook(newer, agent: "juno") }
        let saved = await model.wearEarnedHat(preview, agent: "juno")
        XCTAssertFalse(saved)
        XCTAssertNotNil(model.problem)
        XCTAssertEqual(model.look(of: "juno"), newer)
        let remote = try await link.looks()
        XCTAssertEqual(remote["juno"], newer)
        XCTAssertEqual(remote["heron"], AgentLook())
        let updated = try await reward(model, for: "juno")
        let retried = await model.wearEarnedHat(updated, agent: "juno")
        XCTAssertTrue(retried)
        let actual = try await link.looks()
        newer.hat = preview.choice.hat
        XCTAssertEqual(actual["juno"], newer)
        XCTAssertEqual(actual["heron"], AgentLook())
        XCTAssertNil(model.problem)
    }

    func testEarnedHatRejectsAnEarlierSelectionOfTheSameComputer() async throws {
        let model = phone()
        let preview = try await reward(model, for: "heron")
        model.choose(mac.id)
        await model.refresh()
        XCTAssertNotEqual(model.visitSelection, preview.selection)
        let saved = await model.wearEarnedHat(preview, agent: "heron")
        XCTAssertFalse(saved)
        XCTAssertNil(model.problem)
        let sent = await link.outfits
        XCTAssertTrue(sent.isEmpty)
    }

    func testEarnedHatChecksCurrentJobsAndAllowsOnlyTheHatToChange() async throws {
        let model = phone()
        let preview = try await reward(model, for: "heron")
        var unrelated = preview.choice
        unrelated.outfit = "#122433"
        let changed = VisitDraft(selection: preview.selection, original: preview.original, choice: unrelated)
        let altered = await model.wearEarnedHat(changed, agent: "heron")
        XCTAssertFalse(altered)
        await link.setFinished(Finished(total: 4, byAgent: ["heron": 4]))
        await model.refresh()
        XCTAssertEqual(model.finished.byAgent["heron"], 4)
        let locked = await model.wearEarnedHat(preview, agent: "heron")
        XCTAssertFalse(locked)
        XCTAssertNotNil(model.problem)
        let sent = await link.outfits
        XCTAssertTrue(sent.isEmpty)
    }

    func testOfflineEarnedHatDoesNotQueueAnOutfitOrConfirmSuccess() async throws {
        let model = phone()
        let preview = try await reward(model, for: "heron")
        await link.fail(.wear, .unreachable)
        let saved = await model.wearEarnedHat(preview, agent: "heron")
        XCTAssertFalse(saved)
        XCTAssertNotNil(model.problem)
        XCTAssertNil(model.visitRetry.outfit)
        XCTAssertEqual(phone().look(of: "heron"), preview.original)
    }

    #if canImport(UIKit)
    @MainActor
    func testTheKeyboardDoneKeyClosesTheCreatorDescriptionAtEveryTextSize() async throws {
        try await checkCreatorKeyboard("Blue hat")
    }

    @MainActor
    func testMultilineCreatorInputKeepsFocusAndTextUntilDone() async throws {
        try await checkCreatorKeyboard("Blue\nhat")
    }

    @MainActor
    private func checkCreatorKeyboard(_ words: String) async throws {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) }
            ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        defer {
            window.isHidden = true
            window.rootViewController = nil
            window.windowScene = nil
        }
        typealias Field = UIView & UITextInput
        func views(_ root: UIView) -> [UIView] { [root] + root.subviews.flatMap(views) }
        func text(_ input: Field) -> String? {
            input.textRange(from: input.beginningOfDocument, to: input.endOfDocument).flatMap { input.text(in: $0) }
        }
        for size in [DynamicTypeSize.large, .accessibility2, .accessibility5] {
            let studio = MacLookSettingsView(model: phone())
            let host = UIHostingController(rootView: studio.dynamicTypeSize(size))
            window.rootViewController = host
            window.makeKeyAndVisible()
            var found: Field?
            for _ in 0..<150 where found == nil {
                host.view.layoutIfNeeded()
                found = views(host.view).first { $0 is UITextView || $0 is UITextField } as? Field
                if found == nil { try await Task.sleep(for: .milliseconds(20)) }
            }
            let input = try XCTUnwrap(found, "field \(size)")
            XCTAssertTrue(input.becomeFirstResponder(), "focus \(size)")
            for _ in 0..<25 {
                host.view.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
            let key = (input as? UITextView)?.returnKeyType ?? (input as? UITextField)?.returnKeyType
            XCTAssertEqual(key, .done, "key \(size)")
            let scroll = try XCTUnwrap(views(host.view).compactMap { $0 as? UIScrollView }.first {
                $0 !== input && input.isDescendant(of: $0) && $0.bounds.height > 200
            })
            func visibleBottom() -> CGFloat {
                let edge = scroll.convert(scroll.bounds, to: window).maxY - scroll.adjustedContentInset.bottom
                let keyboard = window.keyboardLayoutGuide.layoutFrame
                return keyboard.height > 0 ? min(edge, keyboard.minY) : edge
            }
            if words.contains("\n") {
                let field = input.convert(input.bounds, to: window)
                scroll.contentOffset.y += field.maxY - visibleBottom() + 4
                host.view.layoutIfNeeded()
            }
            input.insertText(words)
            for _ in 0..<25 {
                host.view.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertTrue(input.isFirstResponder, "still editing \(size)")
            XCTAssertEqual(text(input), words, "inserted \(size)")
            if words.contains("\n") {
                let range = try XCTUnwrap(input.selectedTextRange)
                let caret = input.convert(input.caretRect(for: range.end), to: window)
                XCTAssertLessThanOrEqual(caret.maxY, visibleBottom() + 1, "caret below editor \(size)")
                XCTAssertGreaterThanOrEqual(caret.minY, scroll.convert(scroll.bounds, to: window).minY, "caret above editor \(size)")
            }
            input.insertText("!")
            for _ in 0..<50 where text(input) != words + "!" { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertTrue(input.isFirstResponder, "editing after insertion \(size)")
            XCTAssertEqual(text(input), words + "!")
            input.insertText("\n")
            for _ in 0..<150 where input.isFirstResponder || text(input) != words + "!" {
                host.view.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertFalse(input.isFirstResponder, "closed \(size)")
            XCTAssertEqual(text(input), words + "!", "kept \(size)")
        }
    }
    #endif

    func testAllFieldsSurviveSaveRefreshAndReopen() async throws {
        let model = phone()
        var next = AgentLook()
        next.body = "person"
        next.skin = "s5"
        next.hair = "curly"
        next.color = "#174f60"
        next.outfit = "#cf9284"
        next.wear = "cape"
        next.glasses = "goggles"
        next.face = "freckles"
        next.hat = "party"
        next.mark = "bolt"
        next.desk = "books"
        next.build = "tall"
        let receipt = try JSONSerialization.data(withJSONObject: ["id": "heron", "look": next.fields] as [String: Any])
        XCTAssertEqual(try CreatorReceipt.read(receipt, agent: "heron", requested: next), next)
        let result = await model.saveCreator(next, agent: "heron", expected: AgentLook(), selection: model.visitSelection)
        XCTAssertEqual(result, .saved(next))
        await model.refreshCreator()
        XCTAssertEqual(model.look(of: "heron"), next)
        XCTAssertEqual(phone().look(of: "heron"), next)
        let sent = await link.outfits
        XCTAssertEqual(sent, [next])
    }

    func testConditionalPhoneRequestPreservesAllFieldsAndReportsConflict() throws {
        var next = AgentLook()
        next.body = "bear"
        next.outfit = "#224466"
        let bytes = try ComputerLink.creatorBody(next, expected: AgentLook())
        let body = try JSONDecoder().decode([String: [String: String]].self, from: bytes)
        XCTAssertEqual(body, ["expected": AgentLook().fields, "next": next.fields])
        let url = try XCTUnwrap(URL(string: "https://example.invalid/api/looks/heron"))
        let conflict = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 409, httpVersion: nil, headerFields: nil))
        XCTAssertThrowsError(try ComputerLink.check(conflict, Data())) { XCTAssertEqual($0 as? LinkError, .changed) }
        let old = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: nil))
        XCTAssertThrowsError(try ComputerLink.check(old, Data(#"{"error":"Say which look."}"#.utf8))) {
            XCTAssertEqual($0 as? LinkError, .tooOld)
        }
    }

    func testOfflineFailureDoesNotQueueDressUpOrPublishDraft() async {
        let model = phone()
        await link.fail(.wear, .unreachable)
        var next = AgentLook()
        next.mark = "leaf"
        let result = await model.saveCreator(next, agent: "heron", expected: AgentLook(), selection: model.visitSelection)
        guard case .failed = result else { return XCTFail("Offline save reported success") }
        XCTAssertNil(model.visitRetry.outfit)
        XCTAssertEqual(model.look(of: "heron"), AgentLook())
        XCTAssertEqual(phone().look(of: "heron"), AgentLook())
    }

    #if os(iOS)
    func testDressUpRetainsCustomColoursAndMatchesCreatorHatRequirements() {
        for colour in AgentLook.colors + ["#291451"] {
            let chips = DressUpPanel.values(AgentLook.colors, selected: colour)
            XCTAssertEqual(chips.filter { $0 == colour }.count, 1)
        }
        XCTAssertEqual(DressUpPanel.values(AgentLook.colors, selected: "wrong"), AgentLook.colors)
        for agent in ["heron", "juno"] {
            let rewards = Hats.of(agent)
            for earned in [0, 4, 5, 9, 10, 24, 25, 49, 50] {
                let choices = Hats.choices(for: agent, jobs: earned, saved: "santa")
                XCTAssertEqual(choices.map(\.id), AgentLook.hats)
                let unlocked = Set(choices.filter { $0.requirement == nil }.map(\.id))
                XCTAssertEqual(unlocked, Set(rewards.filter { $0.jobs <= earned }.map(\.id) + ["none", "santa"]))
            }
        }
    }
    #endif

    func testRemoteEditPreventsWrite() async {
        let model = phone()
        var remote = AgentLook()
        remote.hat = "santa"
        await link.setLook(remote)
        let result = await model.saveCreator(AgentLook(), agent: "heron", expected: AgentLook(), selection: model.visitSelection)
        XCTAssertEqual(result, .changed(remote))
        XCTAssertEqual(model.look(of: "heron"), remote)
        let sent = await link.outfits
        XCTAssertTrue(sent.isEmpty)
    }

    func testSaveConflictsWhenMacChangesAfterThePhoneRead() async {
        let model = phone()
        var other = AgentLook()
        other.hat = "chef"
        var draft = AgentLook()
        draft.hat = "graduate"
        await link.before(.wear) { [link, other] in await link.setLook(other) }
        let result = await model.saveCreator(draft, agent: "heron", expected: AgentLook(), selection: model.visitSelection)
        XCTAssertEqual(result, .changed(other))
        XCTAssertEqual(model.look(of: "heron"), other)
        XCTAssertEqual(phone().look(of: "heron"), other)
        XCTAssertNil(model.visitRetry.outfit)
        let remote = try? await link.looks()
        XCTAssertEqual(remote?["heron"], other)
        let retry = await model.saveCreator(draft, agent: "heron", expected: other, selection: model.visitSelection)
        XCTAssertEqual(retry, .saved(draft))
        XCTAssertEqual(phone().look(of: "heron"), draft)
    }

    func testReselectionDuringPreflightStopsTheWrite() async {
        let model = phone()
        let selection = model.visitSelection
        await link.before(.looks) { [mac] in await model.choose(mac.id) }
        var next = AgentLook()
        next.wear = "backpack"
        let result = await model.saveCreator(next, agent: "heron", expected: AgentLook(), selection: selection)
        guard case .failed = result else { return XCTFail("Stale selection accepted") }
        XCTAssertNotEqual(model.visitSelection, selection)
        XCTAssertEqual(model.look(of: "heron"), AgentLook())
        let sent = await link.outfits
        XCTAssertTrue(sent.isEmpty)
    }
}
