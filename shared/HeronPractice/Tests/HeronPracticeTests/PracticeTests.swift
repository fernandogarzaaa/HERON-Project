import Foundation
import XCTest
@testable import HeronPractice

@MainActor
final class PracticeTests: XCTestCase {
    func testPairedPracticeChecksAccessBeforeOpeningAudioOrResumingText() async {
        for mode in [PracticeMode.voice, .text] {
            for reply in ["true", "null", "unreachable"] {
                let room = Room()
                room.paired = true
                room.words = ["My saved answer"]
                let store = room.store
                await store.load()
                await store.open("p1")
                XCTAssertTrue(store.canResume)
                room.intercept = { request in
                    guard case .room = request else { return nil }
                    if reply == "unreachable" { throw URLError(.notConnectedToInternet) }
                    return Data(#"{"read_only":\#(reply),"kinds":[],"people":[],"practices":[]}"#.utf8)
                }
                await store.resume(mode)
                XCTAssertFalse(store.isActive)
                XCTAssertEqual(store.shown?.id, "p1")
                XCTAssertEqual(room.voice.opens, 0)
                XCTAssertEqual(store.isReadOnly, reply == "true")
                XCTAssertNotNil(store.note)
                XCTAssertEqual(room.requests, [.room, .one("p1"), .one("p1"), .room])
                store.invalidate()
            }
        }
    }

    func testPairedStartCannotOpenTheMicrophoneAfterWriteAccessEnds() async {
        let room = Room()
        room.paired = true
        let store = room.store
        await store.load()
        store.about = "A design job"
        XCTAssertTrue(store.canStart)
        room.intercept = { request in
            guard case .room = request else { return nil }
            return Data(#"{"read_only":true,"kinds":[],"people":[],"practices":[]}"#.utf8)
        }
        await store.start(.voice)
        XCTAssertFalse(store.isActive)
        XCTAssertTrue(store.isReadOnly)
        XCTAssertEqual(room.voice.opens, 0)
        XCTAssertEqual(room.requests, [.room, .room])
        store.invalidate()
    }

    func testDismissingPracticeBeforeTheTranscriptLoadsCancelsThePendingOpen() async {
        let room = await Room.ready()
        let store = room.store
        room.intercept = { [weak store] request in
            guard case .one = request else { return nil }
            store?.suspend()
            return try Room.detail(words: ["Saved answer"])
        }
        await store.open("p1")
        XCTAssertNil(store.shown)
        XCTAssertFalse(store.isLoading)
        XCTAssertFalse(store.isActive)
        XCTAssertEqual(room.voice.opens, 0)
    }

    func testPairedWordCheckHonorsNewViewOnlyAccess() async {
        let room = Room()
        room.paired = true
        room.readOnly = false
        let store = room.store
        await store.load()
        store.vocabulary = "Maple"
        room.readOnly = true
        await store.checkWords()
        XCTAssertEqual(room.voice.opens, 0)
        XCTAssertFalse(store.isActive)
        XCTAssertTrue(store.isReadOnly)
    }

    func testScenarioNamesAreCheckedLocallyAndClearingStartsWithoutHints() async throws {
        let room = await Room.ready()
        let store = room.store
        let before = room.requests.count
        store.vocabulary = "Max, Maxine,  mAx, North    West\nNorth West, " + String(repeating: "x", count: 65)
        store.kindID = "pitch"
        XCTAssertTrue(store.vocabulary.isEmpty)
        await store.checkWords()
        XCTAssertEqual(room.voice.opens, 0)
        store.kindID = "interview"
        let task = Task { await store.checkWords() }
        await until { room.voice.live }
        XCTAssertTrue(store.isTestingWords)
        XCTAssertEqual(room.voice.listening.first?.terms, ["Max", "Maxine", "North West"])
        room.voice.emit(.partial("Meet"))
        XCTAssertEqual(store.hearing, "Meet")
        room.voice.emit(.phrase("Meet Maxine at North West.", cutIn: false))
        await task.value
        let heard = try XCTUnwrap(store.trialText)
        XCTAssertEqual(PracticeVocabulary(store.vocabulary).matches(heard), ["Maxine", "North West"])
        XCTAssertEqual(room.requests.count, before)
        XCTAssertFalse(room.voice.live)
        XCTAssertFalse(store.isActive)
        store.vocabulary = ""
        XCTAssertNil(store.trialText)
        await store.start(.voice)
        XCTAssertEqual(room.voice.listening.last, PracticeListening())
        store.invalidate()
    }

    func testCheckingNamesCannotReopenAfterCancellationOrAccessChange() async {
        let room = await Room.ready()
        let store = room.store
        let wait = Hold()
        room.voice.permission = wait
        store.vocabulary = "Cocoa"
        let trial = Task { await store.checkWords() }
        await until { wait.waiting }
        let old = room.voice.receive
        store.finishCheck()
        wait.release()
        await trial.value
        old?(.phrase("Cocoa", cutIn: false))
        XCTAssertFalse(room.voice.live)
        XCTAssertNil(store.trialText)
        room.readOnly = true
        await store.load()
        XCTAssertTrue(store.vocabulary.isEmpty)
        await store.checkWords()
        XCTAssertEqual(room.voice.opens, 1)
        XCTAssertTrue(room.said.isEmpty)
        XCTAssertNil(store.practice)
    }

    func testPaceBelongsToTheSavedVoiceAnswerAndExcludesFiveSecondsOfSilence() async throws {
        let room = await Room.ready()
        let store = room.store
        store.reportPace = true
        store.reviewBeforeSending = true
        await store.start(.voice)
        XCTAssertEqual(room.voice.listening.last?.reportPace, true)
        let index = try XCTUnwrap(store.practice?.lines.count)
        let a = try XCTUnwrap(SpeechMark(words: "One", start: 600, duration: 500))
        let b = try XCTUnwrap(SpeechMark(words: "two", start: 6_100, duration: 500))
        room.voice.emit(.phrase("One two.", cutIn: true, marks: [a, b]))
        await until { store.isReviewingVoice }
        XCTAssertTrue(store.timings(for: try XCTUnwrap(store.practice)).isEmpty)
        await store.sendText()
        let saved = try XCTUnwrap(store.practice)
        let pace = try XCTUnwrap(store.timings(for: saved)[index])
        XCTAssertEqual(pace.duration, 6)
        XCTAssertEqual(pace.speaking, 1)
        XCTAssertEqual(pace.passages.last?.pauseBefore, 5)
        XCTAssertEqual(pace.passages.last?.words, "two")
        XCTAssertEqual(pace.wordsPerMinute, 120)
        XCTAssertTrue(pace.overlap)
        await store.end()
        XCTAssertEqual(store.timings(for: saved)[index], pace)
        store.reportPace = false
        XCTAssertTrue(store.timings(for: saved).isEmpty)
    }

    func testFiveSecondPauseAcrossRecognizerPhrasesKeepsOneAnswerAndRespectsReview() async throws {
        for review in [true, false] {
            let room = await Room.ready()
            let store = room.store
            store.reportPace = true
            store.reviewBeforeSending = review
            await store.start(.voice)
            let wait = Hold()
            room.longPause = wait
            let a = try XCTUnwrap(SpeechMark(words: "One", start: 600, duration: 500))
            let b = try XCTUnwrap(SpeechMark(words: "two", start: 6_100, duration: 500))
            room.voice.emit(.phrase("One.", cutIn: true, marks: [a]))
            await until { wait.waiting || !room.said.isEmpty || store.isReviewingVoice }
            guard wait.waiting else { return XCTFail("The first phrase ended the answer too early.") }
            room.now.addTimeInterval(5)
            room.voice.emit(.partial("tw"))
            XCTAssertTrue(room.said.isEmpty)
            XCTAssertFalse(store.isReviewingVoice)
            room.longPause = nil
            wait.release()
            room.voice.emit(.phrase("two.", cutIn: false, marks: [b]))
            if review {
                await until { store.isReviewingVoice }
                XCTAssertEqual(store.draft, "One. two.")
                XCTAssertTrue(room.said.isEmpty)
                await store.sendText()
            }
            await until { store.practice?.lines.count == 3 }
            XCTAssertEqual(room.said.map(\.text), ["One. two."])
            let saved = try XCTUnwrap(store.practice)
            let timing = try XCTUnwrap(store.timings(for: saved)[1])
            XCTAssertEqual(timing.passages.last?.pauseBefore, 5)
            XCTAssertEqual(timing.passages.last?.words, "two")
            XCTAssertEqual(timing.wordsPerMinute, 120)
            XCTAssertTrue(timing.overlap)
            store.invalidate()
        }
    }

    func testOnlyUnchangedConsentingAnswersCanShowTiming() async throws {
        for edit in [false, true] {
            let room = await Room.ready()
            let store = room.store
            store.reportPace = edit
            store.reviewBeforeSending = true
            await store.start(.voice)
            let mark = try XCTUnwrap(SpeechMark(words: "Max", start: 1_200, duration: 470))
            room.voice.emit(.phrase("Max", cutIn: false, marks: [mark]))
            await until { store.isReviewingVoice }
            if edit { store.draft = "Maxine" }
            await store.sendText()
            let saved = try XCTUnwrap(store.practice)
            XCTAssertTrue(store.timings(for: saved).isEmpty)
            XCTAssertEqual(room.said.first?.text, edit ? "Maxine" : "Max")
            store.invalidate()
        }
    }

    func testTimingRejectsMissingOffsetsAndCountsOverlappingSegmentsOnlyOnce() throws {
        XCTAssertNil(SpeechMark(words: "bad", start: Int64.max, duration: 19))
        XCTAssertNil(SpeechMark(words: "bad", start: 1, duration: 0))
        let first = try XCTUnwrap(SpeechMark(words: "a", start: 15, duration: 700))
        let second = try XCTUnwrap(SpeechMark(words: "b", start: 515, duration: 500))
        XCTAssertEqual(RehearsalTiming([first, second], overlap: false)?.speaking, 1)
        XCTAssertNil(RehearsalTiming([second, first], overlap: false))
        XCTAssertEqual(PracticeVocabulary((1...90).map(String.init).joined(separator: ",")).terms.count, 40)
    }

    func testWirePreservesPathSegmentsBodyAndTimeout() async throws {
        let request = PracticeRequest.say("a/b?c", text: "A \"quote\".", after: 3, cutIn: true, turnID: "turn-1")
        let wire = try request.wire
        XCTAssertEqual(wire.path, "/practice/a%2Fb%3Fc/say")
        XCTAssertEqual(wire.method, "POST")
        let body = try JSONSerialization.jsonObject(with: XCTUnwrap(wire.body)) as? NSDictionary
        XCTAssertEqual(body, ["text": "A \"quote\".", "after": 3, "cut_in": true, "turn_id": "turn-1"])
        let setup = PracticeSetup(kind: "pitch", person: "quill", about: "Meal plans", minutes: 5)
        let start = try PracticeRequest.start(setup).wire
        let fields = try JSONSerialization.jsonObject(with: XCTUnwrap(start.body)) as? NSDictionary
        XCTAssertEqual(fields, ["kind": "pitch", "person": "quill", "about": "Meal plans", "minutes": 5])
        XCTAssertEqual(try PracticeRequest.room.wire.method, "GET")
        XCTAssertNil(try PracticeRequest.one("p").wire.body)
        XCTAssertEqual(try PracticeRequest.delete("p").wire.method, "DELETE")
        let discard = try PracticeRequest.discardEmpty("p").wire
        XCTAssertEqual(discard.method, "POST")
        XCTAssertEqual(discard.path, "/practice/p/discard-empty")
        XCTAssertEqual(discard.body, Data("{}".utf8))
        XCTAssertEqual(try PracticeRequest.finish("p").wire.body, Data("{}".utf8))
        XCTAssertEqual(request.timeout, 75)
        XCTAssertEqual(PracticeRequest.start(setup).timeout, 75)
        XCTAssertEqual(PracticeRequest.finish("p").timeout, 200)
        XCTAssertEqual(PracticeRequest.discardEmpty("p").timeout, 60)
    }

    func testOpenPracticePinsOnlyADeviceLocalTokenAndNeverResumesTheMicrophone() async throws {
        let suite = "PracticeShortcut-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let shortcut = PracticeShortcut(settings: defaults, owner: "office")
        let room = await Room.ready(shortcut: shortcut)
        let store = room.store
        await store.start(.text)
        XCTAssertFalse(store.requestShortcut())
        XCTAssertFalse(store.canSaveDraft)
        store.draft = "A private answer"
        await store.sendText()
        store.draft = "Keep this unsent"
        await store.saveDraft()
        XCTAssertTrue(store.isOn)
        XCTAssertEqual(store.draft, "Keep this unsent")
        store.draft = ""
        room.draftID = "p1"
        XCTAssertTrue(store.canSaveDraft)
        let before = room.requests
        await store.saveDraft()
        XCTAssertEqual(room.requests, before + [.room])
        XCTAssertEqual(store.shown?.id, "p1")
        XCTAssertTrue(store.canPinDraft)
        store.setPinned(true)
        XCTAssertTrue(store.isPinned)
        XCTAssertEqual(shortcut.selection, PracticeShortcut.digest("p1"))
        XCTAssertNil(PracticeShortcut(settings: defaults, owner: "home").selection)
        let domain = try XCTUnwrap(defaults.persistentDomain(forName: suite))
        XCTAssertEqual(domain.count, 1)
        XCTAssertFalse(String(describing: domain).contains("A private answer"))
        XCTAssertFalse(String(describing: domain).contains("A design job"))
        store.invalidate()

        let reopened = await Room.ready(shortcut: shortcut)
        reopened.draftID = "p1"
        reopened.words = ["A private answer"]
        reopened.readOnly = true
        let next = reopened.store
        XCTAssertTrue(next.requestShortcut())
        await next.revealShortcut()
        XCTAssertEqual(next.shown?.lines.dropFirst().first?.text, "A private answer")
        XCTAssertTrue(next.isReadOnly)
        XCTAssertFalse(next.canResume)
        await next.resume(.voice)
        await next.sendText()
        XCTAssertFalse(next.isActive)
        XCTAssertEqual(reopened.voice.opens, 0)
        XCTAssertEqual(reopened.requests, [.room, .room, .one("p1")])
        shortcut.forget()
        XCTAssertNil(shortcut.selection)
    }

    func testExpiredPinnedDraftStaysReadableWithoutReopeningVoiceOrRequestingFeedback() async throws {
        let suite = "PracticeShortcut-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let shortcut = PracticeShortcut(settings: defaults, owner: "office")
        _ = shortcut.select("p1")
        let room = await Room.ready(shortcut: shortcut)
        let store = room.store
        room.draftID = "p1"
        room.words = ["My saved answer"]
        room.now.addTimeInterval(600)
        XCTAssertTrue(store.requestShortcut())
        await store.revealShortcut()
        XCTAssertEqual(store.shown?.lines.dropFirst().first?.text, "My saved answer")
        XCTAssertTrue(store.isPinned)
        XCTAssertFalse(store.canResume)
        let opened = room.requests
        await store.resume(.voice)
        await store.resume(.text)
        XCTAssertFalse(store.isActive)
        XCTAssertEqual(room.voice.opens, 0)
        XCTAssertEqual(room.requests, opened)
        store.setPinned(false)
        XCTAssertNil(shortcut.selection)
        store.repeatShown()
        XCTAssertTrue(store.canStart)
        store.invalidate()
    }

    func testResumeChecksForExpiryDuringRefreshAndPermission() async {
        for expiresDuringRefresh in [true, false] {
            let room = await Room.ready()
            let store = room.store
            room.words = ["My saved answer"]
            await store.open("p1")
            let wait = Hold()
            if expiresDuringRefresh {
                room.intercept = { request in
                    if case .one = request { await wait.wait() }
                    return nil
                }
            } else {
                room.voice.permission = wait
            }
            let resume = Task { await store.resume(.voice) }
            await until { wait.waiting }
            room.now.addTimeInterval(601)
            wait.release()
            await resume.value
            XCTAssertFalse(store.isActive)
            XCTAssertFalse(store.canResume)
            XCTAssertEqual(store.shown?.id, "p1")
            XCTAssertEqual(room.voice.opens, expiresDuringRefresh ? 0 : 1)
            XCTAssertFalse(room.voice.live)
            XCTAssertTrue(room.voice.spoken.isEmpty)
            XCTAssertEqual(room.requests, [.room, .one("p1"), .one("p1")])
            store.invalidate()
        }
    }

    func testDeletedOrCompletedShortcutOffersADraftChooserWithoutOpeningAnotherPractice() async throws {
        let suite = "PracticeShortcut-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let shortcut = PracticeShortcut(settings: defaults, owner: "office")
        for vanished in [true, false] {
            _ = shortcut.select("p1")
            let room = await Room.ready(shortcut: shortcut)
            room.draftID = vanished ? "p2" : "p1"
            room.intercept = { [weak room] request in
                guard case .one("p1") = request else { return nil }
                room?.draftID = "p2"
                return try Room.detail(words: ["Earlier answer"], complete: true)
            }
            let store = room.store
            XCTAssertTrue(store.requestShortcut())
            await store.revealShortcut()
            XCTAssertNil(store.shown)
            XCTAssertTrue(store.choosingDraft)
            XCTAssertFalse(store.canStart)
            XCTAssertNil(shortcut.selection)
            XCTAssertEqual(store.drafts.map(\.id), ["p2"])
            XCTAssertFalse(room.requests.contains(.one("p2")))
            XCTAssertEqual(room.requests.contains(.one("p1")), !vanished)
            XCTAssertEqual(room.voice.opens, 0)
            store.close()
            XCTAssertFalse(store.choosingDraft)
        }
    }

    func testSuspendingWhileRevealingAShortcutDiscardsTheLateTranscript() async throws {
        let suite = "PracticeShortcut-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let shortcut = PracticeShortcut(settings: defaults, owner: "office")
        _ = shortcut.select("p1")
        let room = await Room.ready(shortcut: shortcut)
        room.draftID = "p1"
        let store = room.store
        room.intercept = { [weak store] request in
            guard case .one = request else { return nil }
            store?.suspend()
            return try Room.detail(words: ["Saved answer"])
        }
        XCTAssertTrue(store.requestShortcut())
        await store.revealShortcut()
        XCTAssertNil(store.shown)
        XCTAssertFalse(store.choosingDraft)
        XCTAssertFalse(store.isLoading)
    }

    func testShortcutCannotShowALateResultAfterClosingOrChangingComputer() async throws {
        let suite = "PracticeShortcut-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let shortcut = PracticeShortcut(settings: defaults, owner: "office")
        _ = shortcut.select("p1")
        for changingComputer in [true, false] {
            let room = await Room.ready(shortcut: shortcut)
            room.draftID = "p1"
            let store = room.store
            room.intercept = { [weak store] request in
                guard case .one = request else { return nil }
                if changingComputer { store?.invalidate() } else { store?.close() }
                return try Room.detail(words: ["Private draft"])
            }
            XCTAssertTrue(store.requestShortcut())
            await store.revealShortcut()
            XCTAssertNil(store.shown)
            XCTAssertFalse(store.isActive)
            XCTAssertFalse(store.choosingDraft)
            XCTAssertEqual(room.voice.opens, 0)
        }
    }

    func testMeetingPrepSendsOnlyTheReviewedTextWhenStarting() async throws {
        let room = await Room.ready()
        let store = room.store
        XCTAssertFalse(store.canPrepareMeeting)
        room.readOnly = false
        await store.load()
        room.intercept = { request in
            guard case .prep = request else { return nil }
            return Data("""
            {"meetings":[{"title":"Private event","starts":1000},{"title":"Budget with Pat","starts":2000}],
             "tasks":[{"title":"Quote $500","due":"2027-03-01"},{"title":"Send samples"},{"title":"Private task"}]}
            """.utf8)
        }
        XCTAssertTrue(store.canPrepareMeeting)
        XCTAssertFalse(room.requests.contains(.prep))
        let options = try await store.meetingOptions()
        let fetched = room.requests
        XCTAssertEqual(fetched.last, .prep)
        var selection = PracticePreparation.Selection()
        selection.ask = "Get a deadline"
        XCTAssertNil(selection.preview(in: options))
        selection.meeting = 1
        selection.toggle(0)
        selection.toggle(1)
        selection.toggle(2)
        let preview = try XCTUnwrap(selection.preview(in: options))
        XCTAssertTrue(preview.contains("Budget with Pat"))
        XCTAssertTrue(preview.contains("Quote $500 (due 2027-03-01)"))
        XCTAssertTrue(preview.contains("Send samples"))
        XCTAssertTrue(preview.contains("Get a deadline"))
        XCTAssertFalse(preview.contains("Private"))
        selection.toggle(0)
        XCTAssertFalse(try XCTUnwrap(selection.preview(in: options)).contains("$500"))
        XCTAssertEqual(store.about, "A design job")
        XCTAssertFalse(store.useMeeting("  "))
        XCTAssertFalse(store.useMeeting(String(repeating: "a", count: 4_001)))
        XCTAssertTrue(store.useMeeting("  Budget review. Ask for a deadline.  "))
        XCTAssertEqual(room.requests, fetched)
        XCTAssertEqual(store.kindID, "hard_talk")
        await store.start(.text)
        guard case let .start(sent)? = room.requests.last else { return XCTFail("Expected start") }
        XCTAssertEqual(sent.about, "Budget review. Ask for a deadline.")
        XCTAssertEqual(sent.kind, "hard_talk")
        XCTAssertEqual(store.practice?.kind, sent.kind)
        XCTAssertEqual(store.practice?.about, sent.about)
        XCTAssertEqual(room.voice.opens, 0)
        XCTAssertFalse(store.useMeeting(preview))
        store.invalidate()
    }

    func testMeetingPickerCannotReadOrApplyAfterLosingAccess() async throws {
        let room = await Room.ready()
        let store = room.store
        room.readOnly = false
        await store.load()
        room.intercept = { request in
            guard case .prep = request else { return nil }
            room.readOnly = true
            await store.load()
            return Data(#"{"meetings":[],"tasks":[]}"#.utf8)
        }
        do {
            _ = try await store.meetingOptions()
            XCTFail("A late response must not populate the picker")
        } catch {}
        let requests = room.requests
        XCTAssertFalse(store.canPrepareMeeting)
        XCTAssertFalse(store.useMeeting("Old facts"))
        do {
            _ = try await store.meetingOptions()
            XCTFail("No access")
        } catch {}
        XCTAssertEqual(room.requests, requests)
        XCTAssertEqual(store.about, "A design job")
        room.intercept = nil
    }

    func testCardAsksOnlyWhenTheOwnerChoosesAConnectedPartner() async throws {
        let room = await Room.ready()
        let store = room.store
        let card = try ObjectionCard(objection: "We already have a supplier.", context: "We need delivery by Friday.")
        XCTAssertFalse(store.canAskAboutCards)
        room.intercept = { request in
            switch request {
            case .room:
                return Data(#"{"read_only":false,"kinds":[{"id":"interview","title":"Interview","ask":"Job?","example":"Designer."}],"people":[],"practices":[]}"#.utf8)
            case .cardReply:
                return Data(#"{"reply":"I need it by Friday."}"#.utf8)
            default: return nil
            }
        }
        await store.load()
        let before = room.requests
        XCTAssertTrue(store.canAskAboutCards)
        _ = card.scriptedReply(to: "What is your deadline?")
        XCTAssertEqual(room.requests, before)
        let reply = try await store.askAboutCard(card, answer: "  When do you need it?  ")
        XCTAssertEqual(reply, "I need it by Friday.")
        XCTAssertEqual(room.requests, before + [.cardReply(objection: card.objection, context: card.context, answer: "When do you need it?")])
        XCTAssertTrue(room.said.isEmpty)
        XCTAssertEqual(room.voice.opens, 0)
        room.intercept = { request in
            guard case .room = request else { return nil }
            return Data(#"{"read_only":true,"kinds":[{"id":"interview","title":"Interview","ask":"Job?","example":"Designer."}],"people":[],"practices":[]}"#.utf8)
        }
        await store.load()
        let prior = room.requests
        XCTAssertFalse(store.canAskAboutCards)
        do {
            _ = try await store.askAboutCard(card, answer: "Private words.")
            XCTFail("View-only access requested a provider reply.")
        } catch {}
        XCTAssertEqual(room.requests, prior)
    }

    func testRetryUsesTheExactPromptAndKeepsTheOriginalConversation() async throws {
        let room = await Room.ready()
        let store = room.store
        room.intercept = { request in
            switch request {
            case .one:
                return try Room.detail(words: ["First.", "Another example."], complete: true, revision: 4)
            case .compare:
                return Data(#"""
                {"id":"p1","revision":4,"line":3,"prompt":"How did that go?",
                 "original":"Another example.","retry":"We won 2 awards.",
                 "criteria":[{"id":"example","original":"example","retry":null},
                             {"id":"result","original":null,"retry":"We won 2 awards."},
                             {"id":"question","original":null,"retry":null}]}
                """#.utf8)
            default: return nil
            }
        }
        await store.open("p1")
        let original = try XCTUnwrap(store.shown)
        XCTAssertEqual(original.retryChoices.map(\.line), [1, 3])
        let prompt = try XCTUnwrap(original.retryChoices.last)
        let requestCount = room.requests.count
        let compared = try await store.compare(prompt, answer: "  We won 2 awards.  ")
        XCTAssertEqual(room.requests.count, requestCount + 1)
        XCTAssertEqual(room.requests.last, .compare("p1", line: 3, text: "We won 2 awards.", revision: 4))
        XCTAssertEqual(compared.criteria.first?.original, "example")
        XCTAssertNil(compared.criteria.first?.retry)
        XCTAssertEqual(compared.criteria[1].retry, "We won 2 awards.")
        XCTAssertEqual(store.shown, original)
        XCTAssertTrue(room.said.isEmpty)
        for text in ["", String(repeating: "x", count: 6_001)] {
            do {
                _ = try await store.compare(prompt, answer: text)
                XCTFail("Invalid text was compared")
            } catch {}
        }
        store.close()
        do {
            _ = try await store.compare(prompt, answer: "We won 2 awards.")
            XCTFail("A closed practice was used")
        } catch {}
        XCTAssertEqual(room.requests.count, requestCount + 1)
    }

    func testRetryRejectsWrongEvidenceAndLateReplies() async throws {
        let room = await Room.ready()
        let store = room.store
        let hold = Hold()
        var late = false
        room.intercept = { request in
            switch request {
            case .one:
                return try Room.detail(words: ["First."], revision: 2)
            case .compare:
                if late { await hold.wait() }
                let evidence = late ? "First." : "From another answer."
                return Data(#"""
                {"id":"p1","revision":2,"line":1,"prompt":"Hello, I'm Quill.",
                 "original":"First.","retry":"Retry.",
                 "criteria":[{"id":"example","original":"\#(evidence)","retry":null},
                             {"id":"result","original":null,"retry":null},
                             {"id":"question","original":null,"retry":null}]}
                """#.utf8)
            default: return nil
            }
        }
        await store.open("p1")
        let question = try XCTUnwrap(store.shown?.retryChoices.first)
        do {
            _ = try await store.compare(question, answer: "Retry.")
            XCTFail("A quote from another answer was accepted.")
        } catch {}
        late = true
        let comparison = Task { try await store.compare(question, answer: "Retry.") }
        await until { hold.waiting }
        store.invalidate()
        hold.release()
        do {
            _ = try await comparison.value
            XCTFail("The session was already gone.")
        } catch {}
        XCTAssertNil(store.shown)
    }

    func testRequiresASubjectAndKnownCharacterBeforeOpeningTheMicrophone() async {
        let room = await Room.ready()
        let store = room.store
        XCTAssertTrue(store.canStart)
        store.about = " \n "
        await store.start(.voice)
        store.about = "A design job"
        store.personID = "unknown"
        await store.start(.voice)
        XCTAssertFalse(store.canStart)
        XCTAssertEqual(room.voice.opens, 0)
        XCTAssertEqual(room.requests, [.room])
    }

    func testViewOnlyReloadStopsVoiceAndBlocksAllWritesButKeepsHistory() async throws {
        let room = await Room.ready()
        let store = room.store
        await store.start(.voice)
        room.voice.emit(.partial("Unfinished"))
        room.intercept = { request in
            guard case .room = request else { return nil }
            return Data(#"{"read_only":true,"kinds":[{"id":"interview","title":"Interview","ask":"Job?","example":"Designer."}],"people":[{"id":"quill","name":"Quill","manner":"Direct","look":{"body":"owl"},"voice":{"engine":"kokoro","voice_id":"bm_george"}}],"practices":[]}"#.utf8)
        }
        await store.load()
        XCTAssertTrue(store.isReadOnly)
        XCTAssertFalse(store.isActive)
        XCTAssertFalse(store.canStart)
        XCTAssertFalse(room.voice.live)
        XCTAssertTrue(room.said.isEmpty)
        let before = room.requests
        await store.start(.voice)
        room.words = ["My answer."]
        await store.open("p1")
        XCTAssertTrue(try XCTUnwrap(store.shown).hasSpoken)
        XCTAssertFalse(store.canResume)
        await store.resume(.voice)
        await store.writeFeedback()
        await store.delete("p1")
        XCTAssertEqual(room.voice.opens, 1)
        XCTAssertEqual(room.requests, before + [.one("p1")])
        room.intercept = nil
        await store.load()
        XCTAssertTrue(store.canResume)
    }

    func testResumingShowsTheSavedPartnerWhileConnectingAndKeepsSetupOnCancel() async {
        for mode in [PracticeMode.text, .voice] {
            let room = Room()
            room.paired = mode == .voice
            room.readOnly = false
            room.words = ["I led the project."]
            let store = room.store
            await store.load()
            await store.open("p1")
            XCTAssertEqual(store.shown?.person, "quill")
            XCTAssertEqual(store.personID, "maple")
            let held = Hold()
            if mode == .voice {
                room.voice.permission = held
            } else {
                room.intercept = { request in
                    if case .one = request { await held.wait() }
                    return nil
                }
            }
            let resuming = Task { await store.resume(mode) }
            await until { held.waiting }
            XCTAssertTrue(store.isConnecting)
            XCTAssertEqual(store.person?.id, "quill")
            await store.end()
            held.release()
            await resuming.value
            XCTAssertFalse(store.isActive)
            XCTAssertFalse(room.voice.live)
            XCTAssertEqual(store.shown?.person, "quill")
            store.close()
            XCTAssertEqual(store.person?.id, "maple")
        }
    }

    func testCastPreviewFollowsTheOpenPracticeWithoutChangingSetup() async {
        let room = await Room.ready()
        let store = room.store
        store.personID = "maple"
        XCTAssertEqual(store.castPreviewPerson?.id, "maple")
        await store.open("p1")
        XCTAssertEqual(store.castPreviewPerson?.id, "quill")
        XCTAssertEqual(store.personID, "maple")
        store.close()
        XCTAssertEqual(store.castPreviewPerson?.id, "maple")
        XCTAssertEqual(room.voice.opens, 0)
    }

    func testTextTurnsUpdateTheRubricAndNeverTouchVoice() async throws {
        let room = await Room.ready()
        let store = room.store
        let past = try XCTUnwrap(store.room.practices.first)
        XCTAssertEqual(past.endedAt, 1_798_000_300)
        XCTAssertTrue(past.hasFeedback)
        XCTAssertEqual(past.minutes, 5)
        XCTAssertEqual(store.person?.look.body, "owl")
        XCTAssertEqual(store.person?.voiceEngine, "kokoro")
        store.reportPace = true
        XCTAssertTrue(store.reportPace)
        await store.start(.text)
        XCTAssertEqual(store.practice?.rubric.earned, 0)
        store.draft = "  I led nine people. \n"
        await store.sendText()
        XCTAssertEqual(store.draft, "")
        XCTAssertEqual(store.pending, "")
        XCTAssertEqual(store.practice?.rubric.earned, 1)
        XCTAssertEqual(store.practice?.rubric.possible, 3)
        XCTAssertEqual(store.practice?.rubric.criteria.first?.evidence, "I led nine people.")
        XCTAssertNil(store.practice?.rubric.criteria.last?.evidence)
        XCTAssertTrue(store.timings(for: try XCTUnwrap(store.practice)).isEmpty)
        XCTAssertEqual(store.practice?.numbers.yourShare, 68)
        let first = try XCTUnwrap(room.said.first)
        XCTAssertNotNil(UUID(uuidString: first.id))
        XCTAssertEqual(first.text, "I led nine people.")
        XCTAssertEqual(first.after, 1)
        store.suspend()
        XCTAssertTrue(store.isOn)
        store.draft = "We shipped early."
        await store.sendText()
        XCTAssertEqual(room.said.last?.after, 3)
        XCTAssertTrue(store.timings(for: try XCTUnwrap(store.practice)).isEmpty)
        XCTAssertNotEqual(room.said.last?.id, first.id)
        store.draft = "Unsent draft"
        await store.end()
        XCTAssertEqual(room.said.count, 2)
        XCTAssertTrue(store.timings(for: try XCTUnwrap(store.shown)).isEmpty)
        XCTAssertEqual(store.shown?.feedback?.good.first?.quote, "I led nine people.")
        XCTAssertEqual(store.shown?.feedback?.better.first?.instead, "We shipped a week early.")
        XCTAssertEqual(room.voice.opens + room.voice.closes + room.voice.spoken.count, 0)
        store.repeatShown()
        XCTAssertNil(store.shown)
        XCTAssertEqual(store.personID, "quill")
        XCTAssertEqual(store.minutes, 10)
        XCTAssertTrue(store.canStart)
    }

    func testASecondSendCannotReplaceAnOutstandingTurnOrEraseANewDraft() async {
        let room = await Room.ready()
        let held = Hold()
        room.intercept = { request in
            if case .say = request { await held.wait() }
            return nil
        }
        let store = room.store
        await store.start(.text)
        store.draft = "First answer."
        let sending = Task { await store.sendText() }
        await until { held.waiting }
        store.draft = "Second answer."
        await store.sendText()
        XCTAssertEqual(room.said.count, 1)
        XCTAssertEqual(store.pending, "First answer.")
        held.release()
        await sending.value
        XCTAssertEqual(store.draft, "Second answer.")
        XCTAssertEqual(store.practice?.lines.count, 3)
    }

    func testExpiryDuringASaveLeavesTheNextUnsentDraftForTheOwner() async {
        let room = await Room.ready()
        let store = room.store
        let held = Hold()
        room.intercept = { request in
            if case .say = request { await held.wait() }
            return nil
        }
        await store.start(.text)
        store.draft = "Ready to send."
        let sending = Task { await store.sendText() }
        await until { held.waiting }
        store.draft = "Not ready yet."
        room.now.addTimeInterval(601)
        held.release()
        await sending.value
        XCTAssertTrue(store.isOn)
        XCTAssertEqual(store.draft, "Not ready yet.")
        XCTAssertNotNil(store.problem)
        XCTAssertFalse(room.requests.contains(.finish("p1")))
        await store.end()
        XCTAssertEqual(room.said.map(\.text), ["Ready to send."])
        XCTAssertNotNil(store.shown?.feedback)
    }

    func testContinueInTextKeepsUnsentWordsAndIgnoresLateVoiceCallbacks() async throws {
        let room = await Room.ready()
        let store = room.store
        await store.start(.voice)
        let session = try XCTUnwrap(store.practice)
        let old = room.voice.receive
        room.voice.emit(.phrase("I led", cutIn: true))
        room.voice.emit(.partial("a team."))
        store.continueInText()
        XCTAssertFalse(room.voice.live)
        XCTAssertTrue(store.isOn)
        XCTAssertFalse(store.isVoice)
        XCTAssertEqual(store.practice?.id, session.id)
        XCTAssertEqual(store.practice?.timeIsUpAt, session.timeIsUpAt)
        XCTAssertEqual(store.draft, "I led a team.")
        XCTAssertTrue(store.pending.isEmpty)
        XCTAssertTrue(store.hearing.isEmpty)
        store.draft = "I led a team of five."
        store.continueInText()
        old?(.phrase("Other words", cutIn: false))
        old?(.lost("Old microphone"))
        store.suspend()
        XCTAssertTrue(store.isOn)
        XCTAssertTrue(room.said.isEmpty)
        await store.sendText()
        XCTAssertEqual(room.said.map(\.text), ["I led a team of five."])
        XCTAssertEqual(room.said.map(\.cutIn), [true], "how it was said comes along")
        XCTAssertEqual(room.voice.closes, 1)
        await store.end()
    }

    func testContinueInTextLetsAnOutstandingAnswerFinishExactlyOnce() async {
        let room = await Room.ready()
        let held = Hold()
        room.intercept = { request in
            if case .say = request { await held.wait() }
            return nil
        }
        let store = room.store
        await store.start(.voice)
        await until { !room.voice.spoken.isEmpty && !store.isSpeaking }
        room.voice.emit(.phrase("I taught a class.", cutIn: false))
        await until { held.waiting }
        store.continueInText()
        XCTAssertFalse(room.voice.live)
        XCTAssertTrue(store.isSending)
        XCTAssertTrue(store.draft.isEmpty)
        XCTAssertNil(store.problem)
        held.release()
        await until { !store.isSending }
        XCTAssertEqual(store.practice?.lines.filter(\.you).map(\.text), ["I taught a class."])
        XCTAssertEqual(room.said.count, 1)
        XCTAssertEqual(room.voice.spoken.count, 1)
        XCTAssertTrue(store.pending.isEmpty)
        await store.end()
    }

    func testContinueInTextRetainsTheRetryIDForAnUnconfirmedAnswer() async {
        let room = await Room.ready()
        let store = room.store
        await store.start(.voice)
        room.intercept = { request in
            if case .say = request { throw Failure.offline }
            return nil
        }
        room.voice.emit(.phrase("Four teams.", cutIn: true))
        await until { store.problem != nil && !store.isSending }
        store.continueInText()
        XCTAssertFalse(store.isVoice)
        XCTAssertNotNil(store.problem)
        XCTAssertEqual(store.pending, "Four teams.")
        XCTAssertEqual(store.draft, "")
        room.intercept = nil
        await store.retryTurn()
        XCTAssertEqual(room.said.count, 2)
        XCTAssertEqual(room.said.first?.id, room.said.last?.id)
        XCTAssertEqual(room.said.last?.cutIn, true)
        XCTAssertNil(store.problem)
        await store.end()
    }

    func testContinueInTextKeepsTheClockAndNeverDiscardsATimedOutDraft() async throws {
        let room = await Room.ready()
        let store = room.store
        await store.start(.voice)
        room.voice.emit(.partial("Still thinking."))
        store.continueInText()
        room.now = try XCTUnwrap(store.practice?.timeIsUpAt).addingTimeInterval(2)
        await store.endIfExpired()
        XCTAssertTrue(store.isOn)
        XCTAssertEqual(store.draft, "Still thinking.")
        XCTAssertTrue(room.said.isEmpty)
        await store.sendText()
        await until { store.shown?.feedback != nil }
        XCTAssertFalse(store.isActive)
        XCTAssertEqual(room.said.map(\.text), ["Still thinking."])
    }

    func testVoiceReviewSendsOnlyCorrectedWordsAndKeepsTheInterruption() async throws {
        let room = await Room.ready()
        let store = room.store
        store.reviewBeforeSending = true
        room.intercept = { [weak room] request in
            guard case .say(_, let text, _, _, _, _) = request else { return nil }
            room?.words = [text]
            let data = try Room.detail(words: [text])
            let prompt = text == "I led fifty people." ? "How did you manage fifty people?" : "Unexpected size"
            return Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "How did that go?", with: prompt).utf8)
        }
        await store.start(.voice)
        store.reviewBeforeSending = false
        XCTAssertTrue(store.reviewBeforeSending)
        room.voice.emit(.phrase("I led", cutIn: true))
        room.voice.emit(.partial("fift"))
        room.voice.emit(.phrase("fifteen people.", cutIn: false))
        await until { store.isReviewingVoice }
        XCTAssertTrue(room.voice.muted)
        XCTAssertEqual(store.draft, "I led fifteen people.")
        store.setMuted(false)
        XCTAssertTrue(store.isMuted)
        room.voice.emit(.phrase("A private aside.", cutIn: false))
        XCTAssertEqual(store.draft, "I led fifteen people.")
        XCTAssertTrue(room.said.isEmpty)
        store.draft = "I led fifty people."
        await store.sendText()
        await until { !store.isSpeaking }
        XCTAssertEqual(room.said.map(\.text), ["I led fifty people."])
        XCTAssertTrue(try XCTUnwrap(room.said.first).cutIn)
        XCTAssertEqual(store.practice?.rubric.criteria.first?.evidence, "I led fifty people.")
        XCTAssertEqual(room.voice.spoken.last?.text, "How did you manage fifty people?")
        XCTAssertFalse(store.isReviewingVoice)
        XCTAssertTrue(store.isMuted)
        store.setMuted(false)
        XCTAssertFalse(room.voice.muted)
        await store.end()
        XCTAssertEqual(store.shown?.feedback?.good.first?.quote, "I led fifty people.")
    }

    func testCancelVoiceReviewKeepsTheMicrophoneMutedAndSendsNothing() async {
        let room = await Room.ready()
        let store = room.store
        store.reviewBeforeSending = true
        await store.start(.voice)
        let initial = room.requests
        room.voice.emit(.goodbye("Bye."))
        XCTAssertTrue(store.isReviewingVoice)
        store.draft = String(repeating: "x", count: 6_001)
        await store.sendText()
        XCTAssertNotNil(store.problem)
        store.cancelVoiceReview()
        XCTAssertTrue(store.draft.isEmpty)
        XCTAssertTrue(store.pending.isEmpty)
        XCTAssertNil(store.problem)
        XCTAssertTrue(store.isMuted)
        XCTAssertTrue(store.isVoice)
        room.voice.emit(.phrase("Still private.", cutIn: false))
        await store.retryTurn()
        XCTAssertEqual(room.requests, initial)
        store.setMuted(false)
        room.voice.emit(.phrase("Another try.", cutIn: false))
        await until { store.isReviewingVoice }
        XCTAssertEqual(store.draft, "Another try.")
        await store.end()
        XCTAssertTrue(room.said.isEmpty)
        XCTAssertNil(store.shown)
    }

    func testVoiceReviewNeverFlushesPrivateSpeechDuringInterruptionOrCaptureLoss() async {
        for interrupted in [false, true] {
            let room = await Room.ready()
            let store = room.store
            store.reviewBeforeSending = true
            await store.start(.voice)
            room.voice.emit(.phrase("Not confirmed.", cutIn: false))
            room.voice.emit(.partial("An unfinished thought."))
            XCTAssertTrue(store.hasUnsentDraft)
            if interrupted {
                store.suspend()
            } else {
                room.voice.emit(.lost("The microphone stopped."))
            }
            await until { !store.isActive }
            XCTAssertTrue(room.said.isEmpty)
            XCTAssertTrue(store.hearing.isEmpty)
            XCTAssertTrue(store.draft.isEmpty)
            XCTAssertFalse(room.voice.live)
        }
    }

    func testSwitchingToTextPreservesAReviewedDraftAndNeverOpensTheMicAgain() async {
        let room = await Room.ready()
        let store = room.store
        store.reviewBeforeSending = true
        await store.start(.voice)
        room.voice.emit(.phrase("Fifteen.", cutIn: false))
        await until { store.isReviewingVoice }
        store.draft = "Fifty."
        room.now.addTimeInterval(301)
        await store.endIfQuiet()
        XCTAssertFalse(room.voice.live)
        XCTAssertFalse(store.isVoice)
        XCTAssertEqual(store.draft, "Fifty.")
        XCTAssertTrue(room.said.isEmpty)
        await store.sendText()
        XCTAssertEqual(room.said.map(\.text), ["Fifty."])
        XCTAssertEqual(room.voice.opens, 1)
        await store.end()
    }

    func testAReviewedAnswerThatCutInStillSaysSoWhenItIsFinishedInText() async {
        let room = await Room.ready()
        let store = room.store
        store.reviewBeforeSending = true
        await store.start(.voice)
        room.voice.emit(.phrase("Fifteen.", cutIn: true))
        await until { store.isReviewingVoice }
        store.draft = "Fifty."
        store.continueInText()
        XCTAssertEqual(store.draft, "Fifty.")
        await store.sendText()
        XCTAssertEqual(room.said.map(\.text), ["Fifty."])
        XCTAssertEqual(room.said.map(\.cutIn), [true])
        await store.end()
    }

    func testVoiceWaitsForTheWholeAnswerAndUsesTheCharactersVoice() async {
        let room = await Room.ready()
        let store = room.store
        await store.start(.voice)
        await until { room.voice.spoken.count == 1 && !store.isSpeaking }
        XCTAssertEqual(room.voice.spoken.first?.voice, "bm_george")
        room.voice.emit(.phrase("I led a team.", cutIn: false))
        room.voice.emit(.partial("It had"))
        XCTAssertEqual(store.hearing, "It had")
        XCTAssertEqual(store.pending, "I led a team.")
        room.voice.emit(.phrase("It had nine people.", cutIn: false))
        await until { room.voice.spoken.count == 2 && !store.isSpeaking }
        XCTAssertEqual(room.said.map(\.text), ["I led a team. It had nine people."])
        XCTAssertEqual(room.voice.spoken.last?.text, "How did that go?")
        XCTAssertEqual(store.hearing, "")
        XCTAssertEqual(store.pending, "")
        await store.end()
    }

    func testLatePhraseWithoutPartialExtendsTheSameTurnAndIgnoresTheStaleReply() async throws {
        let room = await Room.ready()
        let held = Hold()
        room.intercept = { request in
            if case .say(_, "I led.", _, _, _, _) = request {
                await held.wait()
                return try Room.detail(words: ["I led."])
            }
            return nil
        }
        let store = room.store
        await store.start(.voice)
        await until { !room.voice.spoken.isEmpty && !store.isSpeaking }
        room.voice.emit(.phrase("I led.", cutIn: true))
        await until { held.waiting }
        room.voice.emit(.phrase("We shipped.", cutIn: false))
        await until { room.said.count == 2 && store.pending.isEmpty }
        let first = try XCTUnwrap(room.said.first)
        let second = try XCTUnwrap(room.said.last)
        XCTAssertEqual(second.id, first.id)
        XCTAssertEqual(second.after, 1)
        XCTAssertTrue(second.cutIn)
        XCTAssertEqual(second.text, "I led. We shipped.")
        held.release()
        await until { held.returned }
        await store.end()
        XCTAssertEqual(store.shown?.lines.filter(\.you).map(\.text), ["I led. We shipped."])
        XCTAssertEqual(room.voice.spoken.count, 2)
    }

    func testPartialStopsAReplyAndFinalPhraseRestartsWithTheSameID() async {
        let room = await Room.ready()
        let held = Hold()
        room.intercept = { request in
            if case .say(_, "First.", _, _, _, _) = request {
                await held.wait()
                throw Failure.offline
            }
            return nil
        }
        await room.store.start(.voice)
        room.voice.emit(.phrase("First.", cutIn: false))
        await until { held.waiting }
        room.voice.emit(.partial("And"))
        held.release()
        await until { held.returned }
        XCTAssertNil(room.store.problem)
        XCTAssertEqual(room.store.pending, "First.")
        room.voice.emit(.phrase("And second.", cutIn: false))
        await until { room.said.count == 2 && room.store.pending.isEmpty }
        XCTAssertEqual(room.said.last?.text, "First. And second.")
        XCTAssertEqual(room.said.first?.id, room.said.last?.id)
        await room.store.end()
    }

    func testARetryUsesTheSameStartIDAndEachAnswerUsesTheLatestRevision() async throws {
        let room = await Room.ready()
        let store = room.store
        var starts: [String] = []
        room.intercept = { request in
            switch request {
            case .start(let setup):
                let data = try XCTUnwrap(request.wire.body)
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                let id = try XCTUnwrap(body["start_id"] as? String)
                XCTAssertEqual(id, setup.startId)
                starts.append(id)
                if starts.count == 1 { throw URLError(.timedOut) }
                return try Room.detail(words: [], revision: 9)
            case .say, .finish:
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.wire.body)) as? [String: Any])
                if case .say = request {
                    XCTAssertEqual(body["revision"] as? Int, 9)
                    return try Room.detail(words: ["Nine."], revision: 10)
                }
                XCTAssertEqual(body["revision"] as? Int, 10)
                return try Room.detail(words: ["Nine."], complete: true, revision: 10)
            default: return nil
            }
        }
        await store.start(.text)
        XCTAssertFalse(store.isOn)
        await store.start(.text)
        XCTAssertTrue(store.isOn)
        XCTAssertEqual(Set(starts).count, 1)
        XCTAssertEqual(starts.count, 2)
        store.draft = "Nine."
        await store.sendText()
        await store.end()
        XCTAssertNotNil(store.shown?.feedback)
    }

    func testIdleTimeoutRespectsTheSelectedDurationAndUnsentWords() async {
        for mode in [PracticeMode.voice, .text] {
            let room = await Room.ready()
            let store = room.store
            await store.start(mode)
            await until { !store.isSpeaking }
            room.now.addTimeInterval(599)
            await store.endIfExpired()
            XCTAssertTrue(store.isOn)
            room.now.addTimeInterval(1)
            if mode == .text {
                store.draft = "Private draft"
                await store.endIfExpired()
                XCTAssertTrue(store.isOn)
                XCTAssertEqual(store.draft, "Private draft")
                store.draft = ""
            }
            await store.endIfExpired()
            XCTAssertFalse(store.isOn)
            XCTAssertTrue(room.requests.contains(.discardEmpty("p1")))
        }
    }

    func testMuteKeepsOnlyFinalWords() async {
        let room = await Room.ready()
        await room.store.start(.voice)
        room.voice.emit(.phrase("Ready to share.", cutIn: false))
        room.voice.emit(.partial("An unfinished aside"))
        room.store.setMuted(true)
        room.voice.emit(.phrase("An unfinished aside", cutIn: false))
        await until { room.said.count == 1 }
        XCTAssertEqual(room.said.first?.text, "Ready to share.")
        XCTAssertTrue(room.store.hearing.isEmpty)
        await room.store.end()
    }

    func testFailedFeedbackReconcilesAnEndedPractice() async throws {
        let room = await Room.ready()
        await room.store.start(.text)
        room.store.draft = "I led nine people."
        await room.store.sendText()
        room.intercept = { request in
            if case .finish = request { throw URLError(.timedOut) }
            if case .one = request {
                let data = try Room.detail(words: ["I led nine people."])
                var saved = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                saved["ended_at"] = 1_798_100_100
                return try JSONSerialization.data(withJSONObject: saved)
            }
            return nil
        }
        await room.store.end()
        XCTAssertEqual(room.store.shown?.endedAt, 1_798_100_100)
        XCTAssertFalse(room.store.canResume)
        XCTAssertNotNil(room.store.feedbackProblem)
        room.intercept = nil
        await room.store.writeFeedback()
        XCTAssertNotNil(room.store.shown?.feedback)
        XCTAssertNil(room.store.feedbackProblem)
    }

    func testMuteAndCutInStopPlaybackAndIgnoreMutedPhrases() async {
        let room = await Room.ready()
        let held = Hold()
        room.voice.playback = held
        let store = room.store
        await store.start(.voice)
        await until { held.waiting }
        XCTAssertTrue(store.isSpeaking)
        XCTAssertEqual(store.mouthLevel, 0.7)
        room.voice.emit(.phrase("Actually, wait.", cutIn: true))
        XCTAssertFalse(store.isSpeaking)
        XCTAssertEqual(store.mouthLevel, 0)
        XCTAssertGreaterThan(room.voice.stops, 0)
        held.release()
        room.voice.playback = nil
        store.setMuted(true)
        XCTAssertTrue(room.voice.muted)
        room.voice.emit(.phrase("Private aside.", cutIn: false))
        store.setMuted(false)
        await until { room.said.count == 1 && store.pending.isEmpty }
        XCTAssertEqual(room.said.first?.text, "Actually, wait.")
        XCTAssertEqual(room.said.first?.cutIn, true)
        await store.end()
    }

    func testEndWhileSavingJoinsTheOutstandingTurnOnlyOnce() async {
        let room = await Room.ready()
        let held = Hold()
        room.intercept = { request in
            if case .say = request { await held.wait() }
            return nil
        }
        let store = room.store
        await store.start(.voice)
        room.voice.emit(.phrase("I led nine people.", cutIn: false))
        await until { held.waiting }
        let ending = Task { await store.end() }
        await until { !room.voice.live }
        XCTAssertTrue(store.isEnding)
        XCTAssertFalse(room.requests.contains(.finish("p1")))
        held.release()
        await ending.value
        XCTAssertEqual(room.said.count, 1)
        XCTAssertEqual(room.requests.filter { $0 == .finish("p1") }.count, 1)
        XCTAssertNotNil(store.shown?.feedback)
    }

    func testLastWordsSurviveSaveFailureEvenWhenEarlierTurnsWereSaved() async {
        let room = await Room.ready()
        let store = room.store
        await store.start(.voice)
        room.voice.emit(.phrase("First.", cutIn: false))
        await until { store.practice?.lines.count == 3 }
        room.intercept = { request in
            if case .say = request { throw Failure.offline }
            return nil
        }
        room.voice.emit(.partial("One last thing"))
        await store.end()
        XCTAssertFalse(room.voice.live)
        XCTAssertFalse(store.isVoice)
        XCTAssertTrue(store.isEnding)
        XCTAssertTrue(store.isActive)
        XCTAssertEqual(store.pending, "One last thing")
        XCTAssertNotNil(store.problem)
        XCTAssertNil(store.shown)
        XCTAssertFalse(room.requests.contains(.finish("p1")))
        let failed = room.requests.last
        room.intercept = nil
        await store.retryTurn()
        XCTAssertEqual(room.requests.filter { $0 == failed }.count, 2)
        XCTAssertEqual(store.shown?.lines.filter(\.you).map(\.text), ["First.", "One last thing"])
        XCTAssertNotNil(store.shown?.feedback)
        XCTAssertFalse(store.isActive)
    }

    func testRetryFailedTextAndThenRetryFeedbackWithoutResendingWords() async {
        let room = await Room.ready()
        let store = room.store
        await store.start(.text)
        room.intercept = { request in
            if case .say = request { throw Failure.offline }
            return nil
        }
        store.draft = "Hello"
        await store.sendText()
        XCTAssertNotNil(store.problem)
        XCTAssertEqual(store.pending, "Hello")
        room.intercept = { request in
            if case .finish = request { throw Failure.offline }
            return nil
        }
        await store.retryTurn()
        XCTAssertNil(store.problem)
        XCTAssertEqual(room.said.count, 2)
        XCTAssertEqual(room.said.first?.id, room.said.last?.id)
        await store.end()
        XCTAssertNotNil(store.feedbackProblem)
        XCTAssertNil(store.shown?.feedback)
        XCTAssertFalse(store.isWritingFeedback)
        room.intercept = nil
        await store.writeFeedback()
        XCTAssertNil(store.feedbackProblem)
        XCTAssertNotNil(store.shown?.feedback)
        XCTAssertEqual(room.said.count, 2)
    }

    func testConfirmedDiscardOpensTheOtherDevicesCopyWithoutFinishingOrDeleting() async {
        let room = await Room.ready()
        let store = room.store
        await store.start(.text)
        room.intercept = { request in
            switch request {
            case .say: throw Failure.changed
            case .one: return try Room.detail(words: ["Saved elsewhere."])
            default: return nil
            }
        }
        store.draft = "Local answer"
        await store.sendText()
        XCTAssertEqual(store.pending, "Local answer")
        await store.discardPendingAndReload()
        XCTAssertFalse(store.isActive)
        XCTAssertTrue(store.canResume)
        XCTAssertEqual(store.shown?.lines.filter(\.you).first?.text, "Saved elsewhere.")
        XCTAssertEqual(store.pending, "")
        XCTAssertFalse(room.requests.contains(.delete("p1")))
        XCTAssertFalse(room.requests.contains(.finish("p1")))
    }

    func testConfirmedDiscardAfterDeletionLeavesTheRoomUsable() async {
        let room = await Room.ready()
        let store = room.store
        await store.start(.voice)
        room.intercept = { request in
            if case .room = request { return nil }
            throw Failure.changed
        }
        room.voice.emit(.partial("Last thought."))
        await store.end()
        XCTAssertEqual(store.pending, "Last thought.")
        await store.discardPendingAndReload()
        XCTAssertNil(store.shown)
        XCTAssertNotNil(store.note)
        XCTAssertTrue(store.canStart)
    }

    func testEmptySessionsHaveAConditionalDiscardAndReportAConflict() async {
        let room = await Room.ready()
        let store = room.store
        await store.start(.text)
        await store.end()
        XCTAssertTrue(room.requests.contains(.discardEmpty("p1")))
        XCTAssertFalse(room.requests.contains(.delete("p1")))
        XCTAssertNil(store.shown)
        await store.start(.text)
        room.intercept = { request in
            if case .discardEmpty = request { throw Failure.changed }
            return nil
        }
        await store.end()
        XCTAssertNotNil(store.note)
        XCTAssertFalse(store.isActive)
    }

    func testDeniedMicrophoneDoesNotStartAPracticeAndTextStillWorks() async {
        let room = await Room.ready()
        room.voice.denied = true
        await room.store.start(.voice)
        XCTAssertFalse(room.store.isActive)
        XCTAssertNotNil(room.store.note)
        XCTAssertEqual(room.requests, [.room])
        await room.store.start(.text)
        XCTAssertTrue(room.store.isOn)
        XCTAssertEqual(room.voice.opens, 1)
        await room.store.end()
    }

    func testCancelDuringPermissionPromptClosesLateMicrophoneAndBlocksDoubleStart() async {
        let room = await Room.ready()
        let held = Hold()
        room.voice.permission = held
        let store = room.store
        let starting = Task { await store.start(.voice) }
        await until { held.waiting }
        XCTAssertTrue(store.isConnecting)
        await store.start(.text)
        await store.end()
        XCTAssertFalse(store.isActive)
        held.release()
        await starting.value
        XCTAssertFalse(room.voice.live)
        XCTAssertEqual(room.requests, [.room])
    }

    func testLateGreetingIsDiscardedAfterHangup() async {
        let room = await Room.ready()
        let held = Hold()
        room.intercept = { request in
            if case .start = request { await held.wait() }
            return nil
        }
        let starting = Task { await room.store.start(.voice) }
        await until { held.waiting }
        await room.store.end()
        XCTAssertFalse(room.voice.live)
        held.release()
        await starting.value
        await until { room.requests.contains(.discardEmpty("p1")) }
        XCTAssertNil(room.store.practice)
        XCTAssertTrue(room.voice.spoken.isEmpty)
    }

    func testSuspendStopsVoiceSynchronouslyAndIgnoresCallbacksFromAnOldCall() async {
        let room = await Room.ready()
        let store = room.store
        await store.start(.voice)
        let old = room.voice.receive
        room.voice.emit(.partial("Keep this."))
        store.suspend()
        XCTAssertFalse(room.voice.live)
        await until { store.shown?.feedback != nil && !store.isWritingFeedback }
        XCTAssertNotNil(store.note)
        XCTAssertEqual(room.said.first?.text, "Keep this.")
        store.repeatShown()
        await store.start(.voice)
        old?(.phrase("Ignore me.", cutIn: false))
        old?(.lost("Old call"))
        XCTAssertTrue(store.isOn)
        XCTAssertEqual(store.pending, "")
        await store.end()
    }

    func testLossWhileConnectedStopsVoiceAndSavesTheLastPhrase() async {
        let room = await Room.ready()
        let store = room.store
        await store.start(.voice)
        room.voice.emit(.phrase("I led nine people.", cutIn: false))
        room.voice.emit(.lost("The microphone closed."))
        XCTAssertFalse(room.voice.live)
        await until { store.shown?.feedback != nil }
        XCTAssertEqual(store.note, "The microphone closed.")
        XCTAssertEqual(room.said.count, 1)
        XCTAssertEqual(room.requests.filter { if case .start = $0 { true } else { false } }.count, 1)
    }

    func testGoodbyeKeepsTheWholeTimedAnswerAndOverlap() async throws {
        let room = await Room.ready()
        let store = room.store
        store.reportPace = true
        await store.start(.voice)
        let index = try XCTUnwrap(store.practice?.lines.count)
        let first = try XCTUnwrap(SpeechMark(words: "I have to go", start: 900, duration: 2_000))
        let last = try XCTUnwrap(SpeechMark(words: "Bye", start: 3_900, duration: 500))
        room.voice.emit(.phrase("I have to go.", cutIn: false, marks: [first]))
        room.voice.emit(.goodbye("Bye.", cutIn: true, marks: [last]))
        XCTAssertFalse(room.voice.live)
        await until { store.shown?.feedback != nil }
        XCTAssertEqual(room.said.map(\.text), ["I have to go. Bye."])
        XCTAssertEqual(room.said.first?.cutIn, true)
        let saved = try XCTUnwrap(store.shown)
        let pace = try XCTUnwrap(store.timings(for: saved)[index])
        XCTAssertTrue(pace.overlap)
        XCTAssertEqual(pace.passages.map(\.words), ["I have to go", "Bye"])
        XCTAssertEqual(pace.passages.last?.pauseBefore, 1)
        XCTAssertEqual(pace.speaking, 2.5)
        XCTAssertEqual(pace.wordsPerMinute, 120)
    }

    func testReviewedGoodbyeNeedsConsentUneditedWordsAndCompleteMarksForTiming() async throws {
        enum Scenario: CaseIterable { case complete, noConsent, missingFirst, missingFinal, edited }
        let first = try XCTUnwrap(SpeechMark(words: "Thanks", start: 200, duration: 500))
        let last = try XCTUnwrap(SpeechMark(words: "Bye", start: 1_700, duration: 500))
        for scenario in Scenario.allCases {
            let room = await Room.ready()
            let store = room.store
            store.reportPace = scenario != .noConsent
            store.reviewBeforeSending = true
            await store.start(.voice)
            let index = try XCTUnwrap(store.practice?.lines.count)
            room.voice.emit(.phrase("Thanks.", cutIn: false, marks: scenario == .missingFirst ? [] : [first]))
            room.voice.emit(.goodbye("Bye.", cutIn: true, marks: scenario == .missingFinal ? [] : [last]))
            XCTAssertTrue(store.isReviewingVoice)
            XCTAssertTrue(store.isMuted)
            XCTAssertEqual(store.draft, "Thanks. Bye.")
            XCTAssertTrue(room.said.isEmpty)
            XCTAssertTrue(store.timings(for: try XCTUnwrap(store.practice)).isEmpty)
            if scenario == .edited { store.draft = "Thanks! Bye." }
            await store.sendText()
            XCTAssertEqual(room.said.map(\.text), [scenario == .edited ? "Thanks! Bye." : "Thanks. Bye."])
            XCTAssertEqual(room.said.first?.cutIn, true)
            let saved = try XCTUnwrap(store.practice)
            let timing = store.timings(for: saved)
            if scenario == .complete {
                XCTAssertEqual(timing[index]?.passages.last?.words, "Bye")
                XCTAssertEqual(timing[index]?.overlap, true)
            } else {
                XCTAssertTrue(timing.isEmpty, "\(scenario)")
            }
            store.invalidate()
        }
    }

    func testGoodbyeEndsItAndIncludesTheOwnersLastWords() async {
        let room = await Room.ready()
        await room.store.start(.voice)
        room.voice.emit(.phrase("I have to go.", cutIn: false))
        room.voice.emit(.goodbye("Bye."))
        XCTAssertFalse(room.voice.live)
        await until { room.store.shown?.feedback != nil }
        XCTAssertEqual(room.said.map(\.text), ["I have to go. Bye."])
    }

    func testTimeLimitWaitsForAReplyAndEndsBothModes() async {
        for mode in [PracticeMode.voice, .text] {
            let room = await Room.ready()
            room.now.addTimeInterval(601)
            await room.store.start(mode)
            let store = room.store
            if mode == .voice {
                await until { room.voice.spoken.count == 1 && !store.isSpeaking }
                let held = Hold()
                room.voice.playback = held
                room.voice.emit(.phrase("All done.", cutIn: false))
                await until { held.waiting }
                XCTAssertTrue(store.isOn)
                held.release()
            } else {
                XCTAssertTrue(store.isOn)
                store.draft = "All done."
                await store.sendText()
            }
            await until { store.shown?.feedback != nil }
            XCTAssertFalse(store.isActive)
        }
    }

    func testQuietTimeoutAppliesToVoiceOnlyAndResetsAfterSpeech() async {
        let room = await Room.ready()
        let store = room.store
        await store.start(.voice)
        await until { room.voice.spoken.count == 1 && !store.isSpeaking }
        room.now.addTimeInterval(299)
        await store.endIfQuiet()
        XCTAssertTrue(store.isOn)
        room.voice.emit(.phrase("Still here.", cutIn: false))
        await until { room.voice.spoken.count == 2 && !store.isSpeaking }
        room.now.addTimeInterval(299)
        await store.endIfQuiet()
        XCTAssertTrue(store.isOn)
        room.now.addTimeInterval(1)
        await store.endIfQuiet()
        XCTAssertFalse(store.isOn)
        XCTAssertNotNil(store.note)
        store.repeatShown()
        await store.start(.text)
        room.now.addTimeInterval(301)
        await store.endIfQuiet()
        XCTAssertTrue(store.isOn)
        await store.end()
    }

    func testResumeRefreshesBeforeOpeningVoiceAndRejectsACompletedPractice() async {
        let room = await Room.ready()
        let store = room.store
        await store.open("p1")
        XCTAssertTrue(store.canResume)
        room.intercept = { request in
            if case .one = request { return try Room.detail(words: ["Finished elsewhere."], complete: true) }
            return nil
        }
        await store.resume(.voice)
        XCTAssertFalse(store.canResume)
        XCTAssertNotNil(store.shown?.feedback)
        XCTAssertFalse(store.isActive)
        XCTAssertEqual(room.voice.opens, 0)
        XCTAssertEqual(room.requests, [.room, .one("p1"), .one("p1")])
    }

    func testResumeUsesTheLatestTranscriptInsteadOfStartingOver() async {
        let room = await Room.ready()
        let store = room.store
        await store.open("p1")
        room.words = ["Saved elsewhere."]
        await store.resume(.text)
        XCTAssertEqual(store.practice?.lines.count, 3)
        XCTAssertNil(store.shown)
        store.draft = "New here."
        await store.sendText()
        XCTAssertEqual(room.said.first?.after, 3)
        XCTAssertEqual(store.practice?.lines.filter(\.you).map(\.text), ["Saved elsewhere.", "New here."])
        await store.end()
    }

    func testANewerRoomLoadWinsEvenIfTheOlderLoadFailsLate() async {
        let room = await Room.ready()
        let store = room.store
        let held = Hold()
        room.intercept = { request in
            if case .room = request {
                await held.wait()
                throw Failure.offline
            }
            return nil
        }
        let loading = Task { await store.load() }
        await until { held.waiting }
        room.intercept = nil
        await store.delete("p0")
        held.release()
        await loading.value
        XCTAssertNil(store.note)
        XCTAssertFalse(store.isLoading)
        XCTAssertTrue(store.room.practices.isEmpty)
    }

    func testReplyWithMissingWordsCannotTriggerFeedback() async {
        let room = await Room.ready()
        let store = room.store
        room.intercept = { request in
            if case .say = request { return try Room.detail(words: ["Not the whole answer."]) }
            return nil
        }
        await store.start(.voice)
        room.voice.emit(.partial("Keep the whole answer."))
        await store.end()
        XCTAssertEqual(store.pending, "Keep the whole answer.")
        XCTAssertNotNil(store.problem)
        XCTAssertFalse(room.requests.contains(.finish("p1")))
    }

    func testPracticeReloadDismissesDeletedHistoryOnlyWhenComplete() async {
        for paired in [false, true] {
            let room = Room()
            room.paired = paired
            let store = room.store
            await store.load()
            await store.open("p0")
            await store.load()
            XCTAssertEqual(store.shown?.id, "p0")
            store.suspend()
            room.intercept = { request in
                guard case .room = request else { return nil }
                return Data(#"{"kinds":[],"people":[],"unavailable":1,"practices":[]}"#.utf8)
            }
            await store.load()
            XCTAssertEqual(store.shown?.id, "p0")
            room.intercept = nil
            room.deleted = true
            await store.load()
            XCTAssertTrue(store.room.practices.isEmpty)
            XCTAssertNil(store.shown)
            XCTAssertFalse(store.canResume)
            store.invalidate()
        }
    }

    func testPracticeReloadCancelsDeletedDetailsButKeepsLiveDraft() async {
        let room = await Room.ready()
        let store = room.store
        let held = Hold()
        room.intercept = { request in
            if case .one("p0") = request { await held.wait() }
            return nil
        }
        let opening = Task { await store.open("p0") }
        await until { held.waiting }
        room.deleted = true
        await store.load()
        held.release()
        await opening.value
        XCTAssertNil(store.shown)
        store.close()
        await store.start(.text)
        store.draft = "Still writing."
        await store.load()
        XCTAssertTrue(store.isOn)
        XCTAssertEqual(store.draft, "Still writing.")
        store.invalidate()
    }

    func testSpokenAnswerLimitCountsJoinedScalarsAndAllowsCorrection() async {
        let first = String(repeating: "a", count: 3_000)
        let second = String(repeating: "b", count: 2_999)
        for suffix in ["", "\u{301}"] {
            let room = await Room.ready()
            let store = room.store
            await store.start(.voice)
            room.voice.emit(.phrase(first, cutIn: true))
            room.voice.emit(.phrase(second + suffix, cutIn: false))
            store.finishVoiceAnswer()
            await until { !store.isSending }
            let answer = first + " " + second + suffix
            if suffix.isEmpty {
                XCTAssertEqual(room.said.map(\.text), [answer])
            } else {
                XCTAssertTrue(room.said.isEmpty)
                XCTAssertTrue(store.isOn)
                XCTAssertFalse(room.voice.live)
                XCTAssertFalse(store.canRetryAnswer)
                XCTAssertTrue(store.pending.isEmpty)
                XCTAssertEqual(store.draft, answer)
                XCTAssertNotNil(store.problem)
                await store.sendText()
                XCTAssertTrue(room.said.isEmpty)
                store.draft = "Shorter."
                await store.sendText()
                XCTAssertEqual(room.said.map(\.text), ["Shorter."])
                XCTAssertEqual(room.said.first?.cutIn, true)
            }
            store.invalidate()
        }
    }

    func testSpokenAnswerLimitKeepsAnUnconfirmedTurnsIdentityWhenEdited() async {
        let room = await Room.ready()
        let store = room.store
        await store.start(.voice)
        room.intercept = { request in
            if case .say = request { throw Failure.offline }
            return nil
        }
        room.voice.emit(.phrase("First.", cutIn: true))
        await until { store.canRetryAnswer }
        let firstID = room.said.first?.id
        let tail = String(repeating: "a", count: 6_000)
        room.voice.emit(.goodbye(tail))
        await until { !store.isSending }
        XCTAssertEqual(room.said.count, 1)
        XCTAssertEqual(store.draft, "First. " + tail)
        XCTAssertFalse(store.canRetryAnswer)
        XCTAssertTrue(store.isOn)
        room.intercept = nil
        store.draft = "First. Then this."
        await store.sendText()
        XCTAssertEqual(room.said.last?.id, firstID)
        XCTAssertEqual(room.said.last?.text, "First. Then this.")
        XCTAssertEqual(room.said.last?.cutIn, true)
        store.invalidate()
    }

    func testOlderSelectionAndDeletedDetailsNeverReappear() async {
        let room = await Room.ready()
        let store = room.store
        for delete in [false, true] {
            let held = Hold()
            room.intercept = { request in
                if case .one("p0") = request { await held.wait() }
                return nil
            }
            let first = Task { await store.open("p0") }
            await until { held.waiting }
            if delete { await store.delete("p0") }
            else { await store.open("p1") }
            held.release()
            await first.value
            XCTAssertEqual(store.shown?.id, delete ? nil : "p1")
            store.close()
        }
        XCTAssertTrue(store.room.practices.isEmpty)
    }

    func testCloseAndReopenSameIDDropsOlderFeedbackEvenWhenCancellationIsIgnored() async {
        let room = await Room.ready()
        room.words = ["A point."]
        let store = room.store
        await store.open("p1")
        let held = Hold()
        room.intercept = { request in
            if case .finish = request { await held.wait() }
            return nil
        }
        let writing = Task { await store.writeFeedback() }
        await until { held.waiting }
        store.close()
        await store.open("p1")
        held.release()
        await writing.value
        XCTAssertFalse(store.isWritingFeedback)
        XCTAssertNil(store.shown?.feedback)
        XCTAssertNil(store.feedbackProblem)
    }

    func testSwitchComputerCancelsRequestsForGoodAndForgetsPrivateState() async {
        let room = await Room.ready()
        let store = room.store
        let held = Hold()
        room.intercept = { request in
            if case .say = request { await held.wait() }
            return nil
        }
        await store.start(.voice)
        let receive = room.voice.receive
        room.voice.emit(.phrase("Personal answer.", cutIn: false))
        await until { held.waiting }
        store.invalidate()
        XCTAssertFalse(room.voice.live)
        held.release()
        await until { held.returned }
        receive?(.lost("Old computer."))
        await store.load()
        await store.open("p1")
        await store.delete("p1")
        XCTAssertTrue(store.room.people.isEmpty)
        XCTAssertNil(store.practice)
        XCTAssertNil(store.shown)
        XCTAssertNil(store.note)
        XCTAssertEqual(store.about + store.draft + store.pending + store.hearing, "")
        XCTAssertFalse(store.canStart)
        XCTAssertFalse(store.isActive)
        XCTAssertFalse(store.isSending)
        XCTAssertEqual(room.requests.count, 3)
    }

    func testWrongSessionReplyKeepsPendingAndWrongDetailsAreNeverDisplayed() async throws {
        let room = await Room.ready()
        room.intercept = { request in
            switch request {
            case .one, .say: return try Room.detail(id: "unrelated", words: ["Other answer."])
            default: return nil
            }
        }
        let store = room.store
        await store.open("p1")
        XCTAssertNil(store.shown)
        XCTAssertNotNil(store.note)
        await store.start(.text)
        store.draft = "Mine."
        await store.sendText()
        XCTAssertNotNil(store.problem)
        XCTAssertEqual(store.pending, "Mine.")
        XCTAssertEqual(store.practice?.id, "p1")
        XCTAssertEqual(store.practice?.lines.count, 1)
    }

    private func until(file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("The expected change did not arrive.", file: file, line: line)
                return
            }
            await Task.yield()
        }
    }
}

private enum Failure: LocalizedError {
    case offline, changed
    var errorDescription: String? {
        switch self {
        case .offline: "The connection closed. Try again."
        case .changed: "The practice changed. Open it again."
        }
    }
}

@MainActor private final class Hold {
    private var continuation: CheckedContinuation<Void, Never>?
    var waiting: Bool { continuation != nil }
    private(set) var returned = false

    func wait() async {
        guard !waiting, !returned else {
            XCTFail("The same operation started twice.")
            return
        }
        await withCheckedContinuation { continuation = $0 }
        returned = true
    }

    func release() {
        continuation?.resume()
        continuation = nil
    }
}

@MainActor private final class Voice: PracticeVoice {
    var permission: Hold?
    var playback: Hold?
    var denied = false
    var live = false
    var muted = false
    var opens = 0
    var closes = 0
    var stops = 0
    var listening: [PracticeListening] = []
    var spoken: [(text: String, voice: String)] = []
    var receive: (@MainActor (PracticeVoiceEvent) -> Void)?
    var mouthLevel: Float { 0.7 }

    func open(for person: PracticePerson, listening: PracticeListening, receive: @escaping @MainActor (PracticeVoiceEvent) -> Void) async throws {
        opens += 1
        self.listening.append(listening)
        self.receive = receive
        if denied { throw Failure.offline }
        await permission?.wait()
        live = true
    }

    func speak(_ text: String, as person: PracticePerson) async throws {
        spoken.append((text, person.voiceID))
        await playback?.wait()
    }

    func setMuted(_ on: Bool) { muted = on }
    func emit(_ event: PracticeVoiceEvent) { receive?(event) }
    func stopSpeaking() { stops += 1 }
    func close() {
        closes += 1
        live = false
        receive = nil
    }
}

@MainActor private final class Room {
    let voice = Voice()
    var longPause: Hold?
    var now = Date(timeIntervalSince1970: 1_798_100_000)
    var intercept: ((PracticeRequest) async throws -> Data?)?
    var requests: [PracticeRequest] = []
    var words: [String] = []
    var deleted = false
    var readOnly: Bool?
    var shortcut: PracticeShortcut?
    var draftID: String?
    var said: [(text: String, after: Int, cutIn: Bool, id: String)] {
        requests.compactMap {
            guard case let .say(_, text, after, cutIn, id, _) = $0 else { return nil }
            return (text, after, cutIn, id)
        }
    }

    var paired = false
    lazy var store = PracticeStore(voice: voice, now: { [weak self] in self?.now ?? .distantPast }, sleep: { [weak self] seconds in
        if seconds == 1.2 { await Task.yield() }
        else if seconds == 6 { await self?.longPause?.wait() }
        else { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
    }, paired: paired, shortcut: shortcut, fetch: { [weak self] request in
        guard let self else { throw CancellationError() }
        return try await self.respond(request)
    })

    static func ready(shortcut: PracticeShortcut? = nil) async -> Room {
        let room = Room()
        room.shortcut = shortcut
        await room.store.load()
        room.store.personID = "quill"
        room.store.about = "A design job"
        return room
    }

    private func respond(_ request: PracticeRequest) async throws -> Data {
        requests.append(request)
        if let data = try await intercept?(request) { return data }
        switch request {
        case .room:
            let unfinished = draftID.map { id in
                """
                {"id":"\(id)","kind":"interview","person":"quill","about":"A design job","minutes":10,
                 "started_at":1798100000,"ended_at":null,"has_feedback":false},
                """
            } ?? ""
            let history = deleted ? "" : unfinished + """
            {"id":"p0","kind":"pitch","person":"maple","about":"An app","minutes":5,"started_at":1798000000,
             "ended_at":1798000300,"has_feedback":true,"headline":"You gave an example."}
            """
            return Data("""
            {"kinds":[{"id":"interview","title":"Interview","ask":"What is the job?","example":"Designer."},
                      {"id":"pitch","title":"Pitch","ask":"What are you pitching?","example":"An app."},
                      {"id":"hard_talk","title":"Hard talk","ask":"What do you need to say?","example":"A raise."}],
             "people":[{"id":"maple","name":"Maple","manner":"Kind and patient.","voice":{"engine":"kokoro","voice_id":"bf_emma"},
                        "look":{"body":"bear","color":"clay","outfit":"cream","wear":"scarf"}},
                       {"id":"quill","name":"Quill","manner":"Precise.","voice":{"engine":"kokoro","voice_id":"bm_george"},
                        "look":{"body":"owl","outfit":"reed","glasses":"round","wear":"bowtie"}}],
             "read_only":\(readOnly.map { String($0) } ?? "null"), "practices":[\(history)]}
            """.utf8)
        case .start(let setup):
            words = []
            return try Self.detail(words: words, setup: setup)
        case .one(let id):
            return try Self.detail(id: id, words: words)
        case .say(let id, let text, _, _, _, _):
            words.append(text)
            return try Self.detail(id: id, words: words)
        case .finish(let id, _):
            return try Self.detail(id: id, words: words, complete: true)
        case .delete:
            deleted = true
            return Data()
        case .prep, .compare, .cardReply: throw Failure.changed
        case .discardEmpty:
            return Data()
        }
    }

    static func detail(id: String = "p1", words: [String], complete: Bool = false, revision: Int? = nil, setup: PracticeSetup? = nil) throws -> Data {
        var lines: [[String: Any]] = [["you": false, "text": "Hello, I'm Quill."]]
        for text in words {
            lines.append(["you": true, "text": text])
            lines.append(["you": false, "text": "How did that go?"])
        }
        let feedback: [String: Any] = [
            "summary": "You gave an example.", "next": "Describe the result.",
            "good": [["quote": words.first ?? "", "note": "Specific.", "instead": ""]],
            "better": [["quote": words.last ?? "", "note": "Give a date.", "instead": "We shipped a week early."]]
        ]
        let criteria: [[String: Any]] = [
            ["id": "example", "title": "Give an example", "tip": "Describe a project.", "met": !words.isEmpty, "evidence": words.first.map { $0 as Any } ?? NSNull()],
            ["id": "result", "title": "Explain the result", "tip": "What changed?", "met": false, "evidence": NSNull()],
            ["id": "question", "title": "Ask a question", "tip": "Ask about the role.", "met": false, "evidence": NSNull()]
        ]
        let data: [String: Any] = [
            "id": id, "kind": setup?.kind ?? "interview", "person": setup?.person ?? "quill",
            "about": setup?.about ?? "A design job", "minutes": setup?.minutes ?? 10,
            "started_at": 1_798_100_000, "ended_at": complete ? 1_798_100_600 as Any : NSNull(),
            "revision": revision.map { $0 as Any } ?? NSNull(),
            "lines": lines, "feedback": complete ? feedback as Any : NSNull(),
            "numbers": ["your_words": 11, "your_share": 68, "longest_answer": 10, "questions": 1, "hedges": 3, "cut_in": 1],
            "rubric": ["earned": words.isEmpty ? 0 : 1, "possible": 3, "criteria": criteria] as [String: Any]
        ]
        return try JSONSerialization.data(withJSONObject: data)
    }
}
