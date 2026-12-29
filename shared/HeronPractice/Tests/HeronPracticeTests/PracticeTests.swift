import Foundation
import XCTest
@testable import HeronPractice

@MainActor
final class PracticeTests: XCTestCase {
    func testResumingShowsTheSavedPartnerWhileConnectingAndKeepsSetupOnCancel() async {
        for mode in [PracticeMode.text, .voice] {
            let room = Room()
            room.paired = mode == .voice
            room.words = ["I led the project."]
            let store = room.store
            await store.load()
            await store.open("p1")
            XCTAssertEqual(store.shown?.person, "quill")
            XCTAssertEqual(store.personID, "maple")
            let held = Hold()
            if mode == .voice {
                room.voice.permission = held
                room.intercept = { request in
                    guard case .room = request else { return nil }
                    return Data(#"{"read_only":false,"kinds":[],"people":[],"practices":[]}"#.utf8)
                }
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

    func testTextTurnsUpdateTheRubricAndNeverTouchVoice() async throws {
        let room = await Room.ready()
        let store = room.store
        let past = try XCTUnwrap(store.room.practices.first)
        XCTAssertEqual(past.endedAt, 1_798_000_300)
        XCTAssertTrue(past.hasFeedback)
        XCTAssertEqual(past.minutes, 5)
        XCTAssertEqual(store.person?.look.body, "owl")
        XCTAssertEqual(store.person?.voiceEngine, "kokoro")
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
        XCTAssertNotEqual(room.said.last?.id, first.id)
        store.draft = "Unsent draft"
        await store.end()
        XCTAssertEqual(room.said.count, 2)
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
    var spoken: [(text: String, voice: String)] = []
    var receive: (@MainActor (PracticeVoiceEvent) -> Void)?
    var mouthLevel: Float { 0.7 }

    func open(for person: PracticePerson, receive: @escaping @MainActor (PracticeVoiceEvent) -> Void) async throws {
        opens += 1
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
    var now = Date(timeIntervalSince1970: 1_798_100_000)
    var intercept: ((PracticeRequest) async throws -> Data?)?
    var requests: [PracticeRequest] = []
    var words: [String] = []
    var deleted = false
    var said: [(text: String, after: Int, cutIn: Bool, id: String)] {
        requests.compactMap {
            guard case let .say(_, text, after, cutIn, id, _) = $0 else { return nil }
            return (text, after, cutIn, id)
        }
    }

    var paired = false
    lazy var store = PracticeStore(voice: voice, now: { [weak self] in self?.now ?? .distantPast }, sleep: { duration in
        if duration == .milliseconds(1_200) { await Task.yield() }
        else { try await Task.sleep(for: duration) }
    }, paired: paired, fetch: { [weak self] request in
        guard let self else { throw CancellationError() }
        return try await self.respond(request)
    })

    static func ready() async -> Room {
        let room = Room()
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
            let history = deleted ? "" : """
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
             "practices":[\(history)]}
            """.utf8)
        case .start:
            words = []
            return try Self.detail(words: words)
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
        case .discardEmpty:
            return Data()
        }
    }

    static func detail(id: String = "p1", words: [String], complete: Bool = false, revision: Int? = nil) throws -> Data {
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
            "id": id, "kind": "interview", "person": "quill", "about": "A design job", "minutes": 10,
            "started_at": 1_798_100_000, "ended_at": complete ? 1_798_100_600 as Any : NSNull(),
            "revision": revision.map { $0 as Any } ?? NSNull(),
            "lines": lines, "feedback": complete ? feedback as Any : NSNull(),
            "numbers": ["your_words": 11, "your_share": 68, "longest_answer": 10, "questions": 1, "hedges": 3, "cut_in": 1],
            "rubric": ["earned": words.isEmpty ? 0 : 1, "possible": 3, "criteria": criteria] as [String: Any]
        ]
        return try JSONSerialization.data(withJSONObject: data)
    }
}
