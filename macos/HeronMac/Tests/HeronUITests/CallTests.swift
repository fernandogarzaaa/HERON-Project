import AppKit
import HeronAvatar
import HeronCore
import QuartzCore
import SwiftUI
import XCTest
@testable import HeronUI

/// A voice call: when a phrase is over, what interrupts the agent, and what the call sends and stops.
@MainActor
final class CallTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_798_100_000)

    override func tearDown() {
        TestDefaults.removeAll()
        super.tearDown()
    }

    private struct Phone {
        var model: AppModel
        var preview: PreviewCoreClient
        var capture: FakeTalkCapture
        var speaker: FakePlaybackEngine
    }

    private func phone() async throws -> Phone {
        let preview = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: now)
        try await preview.acceptRiskNotice(version: 3)
        let capture = FakeTalkCapture()
        let speaker = FakePlaybackEngine()
        let audio = AudioOut(client: preview, engine: speaker, system: FakeSystemVoice())
        let model = AppModel(client: preview, preferences: DisplayPreferences(defaults: TestDefaults.make()),
                             audio: audio, capture: capture, now: { self.now })
        return Phone(model: model, preview: preview, capture: capture, speaker: speaker)
    }

    private func waitUntil(_ what: String, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async {
        for _ in 0..<2_500 {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTFail("Timed out waiting for \(what)", file: file, line: line)
    }

    // MARK: Words

    func test_aPhraseEndsAfterAPauseAndLaterWhenItSoundsUnfinished() {
        var phrase = PhraseEnd()
        XCTAssertFalse(phrase.isOver(atMs: 10_000), "silence is not a phrase")
        phrase.heard("What's on today", atMs: 1_000)
        phrase.heard("What's on today", atMs: 1_500)
        XCTAssertFalse(phrase.isOver(atMs: 1_000 + PhraseEnd.pauseMs - 1))
        XCTAssertTrue(phrase.isOver(atMs: 1_000 + PhraseEnd.pauseMs), "hearing the same again does not make it longer")
        phrase.heard("What's on today and", atMs: 2_000)
        XCTAssertFalse(phrase.isOver(atMs: 2_000 + PhraseEnd.pauseMs))
        XCTAssertTrue(phrase.isOver(atMs: 2_000 + PhraseEnd.unfinishedPauseMs))
        phrase.reset()
        XCTAssertFalse(phrase.isOver(atMs: 60_000))
    }

    func test_onlyRealWordsInterrupt() {
        let said = ["You have two meetings today.", "Please wait for the first at nine."]
        func cuts(_ words: String, echoCancelled: Bool = true) -> Bool { CallWords.interrupt(words, over: said, echoCancelled: echoCancelled) }
        XCTAssertTrue(cuts("Actually"))
        XCTAssertTrue(cuts("Stop!"))
        XCTAssertTrue(cuts("wait"), "also when the agent has just said it")
        XCTAssertFalse(cuts("Yeah, okay"))
        XCTAssertFalse(cuts("two meetings today"), "the agent's own words")
        XCTAssertFalse(cuts(""))
        XCTAssertFalse(cuts("two meanings to day", echoCancelled: false), "a misheard echo")
        XCTAssertFalse(cuts("wait", echoCancelled: false))
        XCTAssertTrue(cuts("can you move that to Friday", echoCancelled: false))
    }

    func test_goodbyeHangsUp() {
        XCTAssertTrue(CallWords.hangsUp("Goodbye, Mango!", agent: "Mango"))
        XCTAssertTrue(CallWords.hangsUp("hang up", agent: "Mango"))
        XCTAssertFalse(CallWords.hangsUp("Say goodbye to Ada for me", agent: "Mango"))
        XCTAssertFalse(CallWords.hangsUp("Mango", agent: "Mango"))
    }

    func test_aYesIsToldFromAnotherRequest() {
        XCTAssertTrue(CallWords.isAssent("Sure, go ahead."))
        XCTAssertTrue(CallWords.isAssent("yes please"))
        XCTAssertFalse(CallWords.isAssent("yes but send it to Ada"))
        XCTAssertFalse(CallWords.isAssent(""))
    }

    // MARK: The call

    func test_aCallSaysHelloHearsPhraseAfterPhraseAndHangsUp() async throws {
        let phone = try await phone()
        let call = phone.model.call
        await phone.model.startCall()
        XCTAssertTrue(call.isOn)
        XCTAssertTrue(phone.model.voice.isOnCall)
        // The two sentences are fetched side by side, so either request can come first.
        await waitUntil("the hello") {
            let asked = phone.preview.speakRequests
            return asked.count == 2 && asked.contains { $0.text.hasPrefix("Hi, it's") } && !phone.model.audio.isSpeaking
        }
        phone.capture.hearSoFar("What's on")
        await waitUntil("the caption") { call.hearing == "What's on" }
        XCTAssertEqual(call.phase, .hearing)
        phone.capture.hear(HeardPhrase(words: "What's on today?"))
        await waitUntil("the first phrase") { phone.preview.sentUtterances.count == 1 }
        phone.capture.hear(HeardPhrase(words: "And tomorrow?"))
        await waitUntil("the second phrase") { phone.preview.sentUtterances.count == 2 }
        XCTAssertEqual(phone.preview.sentUtterances.map(\.0.text), ["What's on today?", "And tomorrow?"])
        XCTAssertTrue(phone.preview.sentUtterances.allSatisfy { $0.0.isCall && $0.0.source == .talk && !$0.0.interrupted })
        phone.capture.hear(HeardPhrase(words: "Goodbye"))
        await waitUntil("the end") { !call.isOn }
        XCTAssertFalse(phone.capture.started, "the microphone is closed")
        XCTAssertEqual(phone.preview.sentUtterances.count, 2, "goodbye is for the call, not the agent")
    }

    func testCallStatusStaysWithTheVisibleAgentDuringAnotherVoicePreview() async throws {
        let phone = try await phone()
        let call = phone.model.call
        let audio = phone.model.audio
        await phone.model.startCall()
        defer { call.hangUp() }
        await waitUntil("greeting") { phone.preview.speakRequests.count == 2 && !audio.isSpeaking }
        phone.speaker.holdPlayback()
        audio.enqueue("I will read this aloud.", agent: "oak")
        await waitUntil("the preview") { audio.saying != nil }
        XCTAssertEqual(call.phase, .listening)
        call.answering(run: "oak-turn", session: "talk", agent: "oak")
        XCTAssertEqual(call.phase, .speaking)
        call.answering(run: "main-turn", session: "talk", agent: NamedAgent.defaultID)
        XCTAssertEqual(call.phase, .thinking)
        audio.stop()
    }

    func test_talkingOverTheAnswerStopsItAndSaysSo() async throws {
        let phone = try await phone()
        let call = phone.model.call
        await phone.model.startCall()
        await waitUntil("the hello") { phone.preview.speakRequests.count == 2 && !phone.model.audio.isSpeaking }
        call.answering(run: "r1", session: "talk", agent: nil)
        XCTAssertEqual(call.phase, .thinking)
        phone.speaker.holdPlayback()
        phone.model.audio.enqueue("You have two meetings today.")
        await waitUntil("the answer") { phone.model.audio.saying != nil }
        XCTAssertEqual(call.phase, .speaking)
        phone.capture.hearSoFar("yeah")
        await waitUntil("the nod") { call.hearing == "yeah" }
        XCTAssertTrue(phone.model.audio.isSpeaking, "a nod does not stop it")
        phone.capture.hearSoFar("yeah but move")
        await waitUntil("silence") { !phone.model.audio.isSpeaking }
        phone.capture.hear(HeardPhrase(words: "Yeah but move the first one"))
        await waitUntil("the phrase") { phone.preview.sentUtterances.count == 1 }
        XCTAssertTrue(phone.preview.sentUtterances[0].0.interrupted)
    }

    func test_aSpokenYesNeitherApprovesNorEndsWhatWaits() async throws {
        let phone = try await phone()
        await phone.model.startCall()
        await waitUntil("the hello") { phone.preview.speakRequests.count == 2 && !phone.model.audio.isSpeaking }
        phone.model.approvals.add(ApprovalRequest(id: "a1", tool: "send_email", summary: "Email Ada", risk: "external", detail: "", alwaysRule: nil, canAlways: false, canSession: false,
                                                      tainted: true, outsideSource: nil, reason: nil, sessionID: "talk"))
        phone.capture.hear(HeardPhrase(words: "Sure, go ahead"))
        await waitUntil("the answer") { phone.preview.speakRequests.last?.text == "That one needs a click on your screen." }
        XCTAssertEqual(phone.model.approvals.live.map(\.id), ["a1"])
        XCTAssertTrue(phone.preview.sentUtterances.isEmpty)
    }

    func test_aYesRightAfterTheAnswerIsHeard() async throws {
        let phone = try await phone()
        await phone.model.startCall()
        await waitUntil("the hello") { phone.preview.speakRequests.count == 2 && !phone.model.audio.isSpeaking }
        XCTAssertTrue(phone.model.call.takes(HeardPhrase(words: "Yes"), name: "Heron"))
    }

    func test_aNodOrThanksWhileItWorksIsNotSentAndARequestIs() async throws {
        let phone = try await phone()
        let call = phone.model.call
        await phone.model.startCall()
        await waitUntil("the hello") { phone.preview.speakRequests.count == 2 && !phone.model.audio.isSpeaking }
        call.answering(run: "r1", session: "talk", agent: nil)
        XCTAssertFalse(call.takes(HeardPhrase(words: "Okay"), name: "Heron"))
        XCTAssertFalse(call.takes(HeardPhrase(words: "Thanks"), name: "Heron"))
        XCTAssertFalse(call.takes(HeardPhrase(words: "Yes"), name: "Heron"))
        XCTAssertTrue(call.takes(HeardPhrase(words: "Okay, and move the first one"), name: "Heron"))
        call.ended(run: "r1")
        XCTAssertTrue(call.takes(HeardPhrase(words: "Thanks"), name: "Heron"))
        XCTAssertFalse(call.takes(HeardPhrase(words: "Thanks"), name: "Heron", waiting: true))
        XCTAssertTrue(call.takes(HeardPhrase(words: "Yes"), name: "Heron", waiting: true), "it is then told to click")
    }

    func test_anAnswerThatEndedBeforeItWasKnownIsNotWaitedFor() async throws {
        let phone = try await phone()
        await phone.model.startCall()
        phone.model.call.ended(run: "r1")
        phone.model.call.answering(run: "r1", session: "talk", agent: nil)
        await waitUntil("listening") { phone.model.call.phase == .listening }
    }

    func test_muteReachesTheMicrophoneAndADeniedOneStartsNoCall() async throws {
        let phone = try await phone()
        await phone.model.startCall()
        phone.model.call.setMuted(true)
        XCTAssertTrue(phone.model.call.isMuted)
        XCTAssertEqual(phone.capture.muteChanges, [true])
        phone.model.call.hangUp()
        XCTAssertFalse(phone.model.call.isMuted, "the next call starts unmuted")
        phone.capture.readiness = .microphoneDenied
        await phone.model.startCall()
        XCTAssertFalse(phone.model.call.isOn)
        XCTAssertEqual(phone.model.voice.block, .microphoneDenied)
    }

    func testCallMouthSwitchesOnlyToTheAgentWhoseAudioIsPlaying() async throws {
        let phone = try await phone()
        let call = phone.model.call
        let audio = phone.model.audio
        await phone.model.startCall()
        defer { call.hangUp() }
        await waitUntil("greeting") { phone.preview.speakRequests.count == 2 && !audio.isSpeaking }
        phone.speaker.holdPlayback()
        audio.enqueue("Here is the update.", agent: "oak")
        await waitUntil("playback") { audio.mouth(at: CACurrentMediaTime()) != nil }
        XCTAssertNil(call.mouth(at: CACurrentMediaTime()))
        call.answering(run: "reply", session: "talk", agent: "oak")
        XCTAssertNotNil(call.mouth(at: CACurrentMediaTime()))
        call.answering(run: "return", session: "talk", agent: NamedAgent.defaultID)
        XCTAssertNil(call.mouth(at: CACurrentMediaTime()))
        audio.stop()
        XCTAssertNil(call.mouth(at: CACurrentMediaTime()))
    }

    func test_theMouthFollowsWhatIsHeardAndRestsWhenSilent() async throws {
        let phone = try await phone()
        let call = phone.model.call
        await phone.model.startCall()
        await waitUntil("the hello") { phone.preview.speakRequests.count == 2 && !phone.model.audio.isSpeaking }
        XCTAssertNil(call.mouth(at: CACurrentMediaTime()), "silent")
        phone.speaker.holdPlayback()
        phone.model.audio.enqueue("You have two meetings today.")
        await waitUntil("the answer") { phone.model.audio.saying != nil }
        XCTAssertNotNil(call.mouth(at: CACurrentMediaTime()))
        XCTAssertEqual(call.mouth(at: CACurrentMediaTime() + 3_600), .closed, "after the sentence")
        phone.model.audio.stop()
        XCTAssertNil(call.mouth(at: CACurrentMediaTime()), "interrupted")
        XCTAssertEqual(call.ownerLevel, 0)
        call.hangUp()
        XCTAssertNil(call.ownerLevel)
    }

    func test_aCallEndsWhenTheScreenLocksAndSoDoesTalk() async throws {
        let phone = try await phone()
        await phone.model.startCall()
        phone.model.call.screenLocked()
        XCTAssertFalse(phone.model.call.isOn)
        XCTAssertFalse(phone.capture.started, "the microphone is closed")
        XCTAssertFalse(phone.model.audio.isSpeaking)
        XCTAssertNotNil(phone.model.call.endedNote)
        await phone.model.startCall()
        XCTAssertNil(phone.model.call.endedNote)

        let watcher = FakeSessionWatcher(), capture = FakeTalkCapture()
        let voice = VoiceStore(capture: capture, watcher: watcher)
        var locks = 0
        voice.onLocked = { locks += 1 }
        XCTAssertFalse(watcher.isWatching, "nothing to watch for")
        await voice.toggle()
        watcher.fire(locked: false)
        XCTAssertTrue(voice.microphoneIsOn)
        watcher.fire(locked: true)
        XCTAssertFalse(voice.microphoneIsOn)
        XCTAssertFalse(capture.started)
        XCTAssertEqual(locks, 1)
        XCTAssertFalse(watcher.isWatching)
    }

    func test_aForgottenCallHangsUp() async throws {
        let capture = FakeTalkCapture()
        let preview = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: now)
        let audio = AudioOut(client: preview, engine: FakePlaybackEngine(), system: FakeSystemVoice())
        var time = now
        let call = CallStore(voice: VoiceStore(capture: capture, watcher: FakeSessionWatcher()), audio: audio, client: preview, now: { time })
        await call.start(agent: NamedAgent.defaultID, name: "Heron")
        await waitUntil("the hello") { preview.speakRequests.count == 2 && !audio.isSpeaking }
        time += CallStore.quietSeconds - 1
        call.hangUpIfQuiet()
        XCTAssertTrue(call.isOn)
        call.hears("Are you there")
        time += CallStore.quietSeconds - 1
        call.hangUpIfQuiet()
        XCTAssertTrue(call.isOn, "somebody spoke")
        call.answering(run: "r1", session: "talk", agent: nil)
        time += CallStore.quietSeconds * 2
        call.hangUpIfQuiet()
        XCTAssertTrue(call.isOn, "the agent is still working")
        call.ended(run: "r1")
        time += CallStore.quietSeconds
        call.hangUpIfQuiet()
        XCTAssertFalse(capture.started)
        XCTAssertNotNil(call.endedNote)
    }

    // MARK: Voices

    func test_aVoiceIsHeardBeforeItIsSavedAndMissingOnesAreNotOffered() async throws {
        let phone = try await phone()
        let emma = AgentVoice(engine: "kokoro", voiceID: "bf_emma")
        await phone.model.audio.preview(agentName: "Mango", agent: "mango", voice: emma)
        XCTAssertEqual(phone.preview.speakRequests, [PreviewSpeakRequest(text: "Hi, I'm Mango.", agent: "mango", voice: emma)])
        let options = VoiceOptions(listing: VoiceListing(engines: [VoiceEngineStatus(id: "kokoro", available: true, reason: nil)], voices: [
            VoiceChoice(engine: "kokoro", id: "af_heart", name: "Heart"), VoiceChoice(engine: "kokoro", id: "bf_emma", name: "Emma"),
            VoiceChoice(engine: "kokoro", id: "am_puck", name: "Puck"), VoiceChoice(engine: "kokoro", id: "bm_lewis", name: "Lewis", installed: false),
        ]))
        XCTAssertEqual(options.groups(for: .kokoro).map(\.title), ["American", "British"])
        XCTAssertEqual(options.groups(for: .kokoro).map { $0.voices.map(\.id) }, [["af_heart", "am_puck"], ["bf_emma"]])
        XCTAssertNil(options.missing(emma))
        XCTAssertEqual(options.missing(AgentVoice(engine: "kokoro", voiceID: "bm_lewis"))?.name, "Lewis", "a saved one is still shown")
        let none = VoiceOptions(listing: VoiceListing(engines: [VoiceEngineStatus(id: "system", available: true, reason: nil), VoiceEngineStatus(id: "kokoro", available: true, reason: nil)],
                                                      voices: [VoiceChoice(engine: "kokoro", id: "bm_lewis", name: "Lewis", installed: false)]))
        XCTAssertEqual(none.engines, [.system], "an engine without a voice is not offered")
        XCTAssertTrue(none.voices(for: .kokoro).isEmpty)
    }

    /// The packs as the core says them, with a download of `want` in `state`.
    private func packs(missing: Int, _ want: VoiceWant? = nil, _ state: VoiceDownload.State = .running, received: Int64 = 0, error: String? = nil) -> VoicePackListing {
        VoicePackListing(available: true, packs: [VoicePack(id: "british", title: "British English", voices: 8, missing: missing, bytes: Int64(missing) * 100)],
                         missing: missing, bytes: Int64(missing) * 100,
                         download: want.map { VoiceDownload(want: $0, state: state, received: received, bytes: 300, error: error) })
    }

    func test_aMissingVoiceIsDownloadedAndCanBeUsedAtOnce() async throws {
        let preview = PreviewCoreClient()
        let store = SettingsStore(client: preview, sleep: { _ in await Task.yield() })
        let lily = AgentVoice(engine: "kokoro", voiceID: "bf_lily")
        func voices(installed: Bool) -> VoiceListing {
            VoiceListing(engines: [VoiceEngineStatus(id: "system", available: true), VoiceEngineStatus(id: "kokoro", available: true)],
                         voices: [VoiceChoice(engine: "kokoro", id: "af_heart", name: "Heart"), VoiceChoice(engine: "kokoro", id: "bf_lily", name: "Lily", installed: installed)])
        }
        preview.setVoiceListing(voices(installed: false))
        preview.setVoicePacks([packs(missing: 3)])
        await store.loadVoice()
        XCTAssertNotNil(VoiceOptions(listing: store.voiceListing).missing(lily))
        XCTAssertFalse(store.voicePacks.isBusy)

        preview.setVoicePacks([packs(missing: 3, .voice("bf_lily")), packs(missing: 3, .voice("bf_lily"), received: 150), packs(missing: 2, .voice("bf_lily"), .done)])
        preview.setVoiceListing(voices(installed: true))
        await store.voicePacks.start(.voice("bf_lily"))
        XCTAssertTrue(store.voicePacks.isBusy)
        await store.voicePacks.start(.all)
        XCTAssertEqual(preview.voiceWants, [.voice("bf_lily")], "one at a time")
        await store.voicePacks.settled()
        XCTAssertFalse(store.voicePacks.isBusy)
        XCTAssertNil(VoiceOptions(listing: store.voiceListing).missing(lily), "the picker has it without opening Settings again")
    }

    func test_anEngineIsDownloadedAndRemoved() async throws {
        let read = try CoreWire.voicePacks(Data(#"{"available":true,"packs":[],"engines":[{"id":"pocket","title":"Pocket TTS","about":"Copies.","languages":"English","bytes":10,"memory":20,"credit":"Kyutai","available":true,"installed":false,"warning":"Your Mac has 8 GB."}],"missing":0,"bytes":0,"job":{"pack":null,"voice_id":null,"engine":"pocket","received":5,"bytes":10,"state":"done","error":null}}"#.utf8))
        XCTAssertEqual(read.engines.map(\.id), ["pocket"])
        XCTAssertEqual(read.engines.first?.warning, "Your Mac has 8 GB.")
        XCTAssertEqual(read.download?.want, .engine("pocket"))
        let preview = PreviewCoreClient()
        let store = SettingsStore(client: preview, sleep: { _ in await Task.yield() })
        preview.setVoicePacks([read])
        await store.voicePacks.start(.engine("pocket"))
        await store.voicePacks.settled()
        await store.voicePacks.remove(.engine("pocket"))
        XCTAssertEqual(preview.voiceWants, [.engine("pocket")])
        XCTAssertEqual(preview.voiceRemovals, [.engine("pocket")])
    }

    func test_aFailedDownloadSaysWhyAndCanBeTriedAgain() async throws {
        let preview = PreviewCoreClient()
        let store = SettingsStore(client: preview, sleep: { _ in await Task.yield() })
        preview.setVoicePacks([packs(missing: 3, .pack("british")), packs(missing: 3, .pack("british"), .failed, error: "No internet.")])
        await store.voicePacks.start(.pack("british"))
        await store.voicePacks.settled()
        XCTAssertEqual(store.voicePacks.download(of: .pack("british"))?.error, "No internet.")
        XCTAssertNil(store.voicePacks.download(of: .all), "only the row that failed says so")
        preview.setVoicePacks([packs(missing: 0, .pack("british"), .done)])
        await store.voicePacks.start(.pack("british"))
        await store.voicePacks.settled()
        XCTAssertEqual(store.voicePacks.listing?.missing, 0)
        XCTAssertEqual(preview.voiceWants.count, 2)
    }

    func test_kokoroWithoutAnyFilesCanStillBeDownloaded() {
        let options = VoiceOptions(listing: VoiceListing(engines: [VoiceEngineStatus(id: "system", available: true), VoiceEngineStatus(id: "kokoro", available: false, reason: "Kokoro isn't installed on this Mac.")],
                                                         voices: [VoiceChoice(engine: "kokoro", id: "am_fenrir", name: "Fenrir", installed: false)]))
        XCTAssertEqual(options.withoutFiles(AgentVoice(engine: "kokoro", voiceID: "am_fenrir"))?.name, "Fenrir")
        XCTAssertNil(options.withoutFiles(AgentVoice(engine: "system", voiceID: "system")))
    }

    func test_thePacksWire() throws {
        let json = #"{"available":true,"packs":[{"id":"french","title":"French","voices":1,"missing":1,"bytes":522240}],"missing":41,"bytes":21411840,"job":{"id":2,"pack":"all","voice_id":null,"files":41,"done_files":1,"received":600000,"bytes":21411840,"state":"running","error":null}}"#
        let listing = try CoreWire.voicePacks(Data(json.utf8))
        XCTAssertEqual(listing.packs, [VoicePack(id: "french", title: "French", voices: 1, missing: 1, bytes: 522_240)])
        XCTAssertEqual(listing.download, VoiceDownload(want: .all, state: .running, received: 600_000, bytes: 21_411_840))
        XCTAssertTrue(listing.isDownloading)
        let one = try CoreWire.voicePacks(Data(#"{"available":false,"packs":[],"missing":0,"bytes":0,"job":{"id":1,"pack":null,"voice_id":"bf_lily","received":0,"bytes":1,"state":"failed","error":"Offline."}}"#.utf8))
        XCTAssertEqual(one.download, VoiceDownload(want: .voice("bf_lily"), state: .failed, bytes: 1, error: "Offline."))
        XCTAssertNil(try CoreWire.voicePacks(Data(#"{"available":true,"packs":[],"missing":0,"bytes":0,"job":null}"#.utf8)).download)
    }

    func testTourLinksWaitUntilAFullSizeCallIsMinimized() async throws {
        let phone = try await phone()
        let model = phone.model
        await model.startCall()
        defer { model.call.hangUp() }
        XCTAssertTrue(model.call.isOn)
        model.firstRun.step = .next
        let link = TourLink.page(.sessions)
        model.call.isMinimized = false
        XCTAssertNotNil(link.unavailableReason(in: model))
        XCTAssertNil(TourLink.settings(.connections).unavailableReason(in: model))
        model.call.isMinimized = true
        XCTAssertNil(link.unavailableReason(in: model))
    }

    func testMinimizingTheCallKeepsTheChosenAppearance() async throws {
        let phone = try await phone()
        let model = phone.model
        await model.startCall()
        defer { model.call.hangUp() }
        for style in AvatarStyle.allCases {
            model.preferences.avatarStyle = style
            model.call.isMinimized = false
            XCTAssertEqual(model.callAvatarStyle, style)
            model.call.isMinimized = true
            XCTAssertEqual(model.callAvatarStyle, style)
        }
        model.preferences.avatarStyle = .image
        model.call.answering(run: "oak-turn", session: "talk", agent: "oak")
        let teammate = model.callLook == nil ? AvatarStyle.monogram : .figure
        XCTAssertEqual(model.callAvatarStyle, teammate)
        model.call.isMinimized = false
        XCTAssertEqual(model.callAvatarStyle, teammate)
    }

    func test_theCallGivesItsAgentAnotherVoice() async throws {
        let phone = try await phone()
        let mango = try await phone.preview.addAgent(name: "Mango")
        await phone.model.startCall(with: mango)
        XCTAssertEqual(phone.model.callName, "Mango")
        let emma = AgentVoice(engine: "kokoro", voiceID: "bf_emma")
        await phone.model.setCallVoice(emma)
        XCTAssertEqual(phone.model.callVoice, emma)
        XCTAssertNotEqual(phone.model.settings.voice, emma, "Heron keeps its own")
    }

    func test_theWireCarriesTheCallOnlyWhenThereIsOne() {
        var spoken = SpokenUtterance(text: "Hi", source: .talk, startMs: 1, endMs: 2)
        XCTAssertNil(CoreWire.utteranceBody(spoken, sessionID: nil, agent: nil)["call"])
        spoken.isCall = true
        spoken.interrupted = true
        let body = CoreWire.utteranceBody(spoken, sessionID: nil, agent: nil)
        XCTAssertEqual(body["call"] as? Bool, true)
        XCTAssertEqual(body["interrupted"] as? Bool, true)
    }

    // MARK: Pictures

    /// Writes pictures for a reviewer when `HERON_PROOF_DIR` names a folder, and skips without it.
    func test_renderTheCall() async throws {
        guard let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty else { throw XCTSkip("HERON_PROOF_DIR is not set") }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let phone = try await phone()
        let mango = try await phone.preview.addAgent(name: "Mango")
        let looks = #"{"looks":[{"id":"heron","name":"Heron","look":{}},{"id":"mango","name":"Mango","look":{"body":"fox","color":"clay"}}]}"#
        phone.preview.interceptOffice { _ in Data(looks.utf8) }
        await phone.model.settings.load()
        await phone.model.startCall()
        await waitUntil("the hello") { phone.preview.speakRequests.count == 2 && !phone.model.audio.isSpeaking }
        phone.capture.hearSoFar("What's on my calendar")
        await waitUntil("the caption") { phone.model.call.hearing == "What's on my calendar" }
        try write(CallView(model: phone.model), "1-call-heron", size: WindowMinimum.main, to: dir)
        try write(CallBar(model: phone.model), "2-bar", size: CGSize(width: 900, height: 48), to: dir)
        phone.model.call.hangUp()
        phone.speaker.holdPlayback()
        await phone.model.startCall(with: mango)
        await waitUntil("Mango's hello") { phone.model.audio.saying != nil }
        try write(CallView(model: phone.model), "3-call-agent-speaking", size: WindowMinimum.main, to: dir)
        phone.model.call.hangUp()
    }

    /// Settings › Voice before a download, during one and after one that failed, with a saved voice that is not here.
    func test_renderTheVoicePacks() async throws {
        guard let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty else { throw XCTSkip("HERON_PROOF_DIR is not set") }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let phone = try await phone()
        let sample = try await phone.preview.voicePacks()
        var voices = try await phone.preview.voices()
        voices.voices = voices.voices.map { VoiceChoice(engine: $0.engine, id: $0.id, name: $0.id == "bf_lily" ? "Lily (British, female)" : $0.name, installed: $0.id != "bf_lily") }
        phone.preview.setVoiceListing(voices)
        try await phone.preview.setVoice(AgentVoice(engine: "kokoro", voiceID: "bf_lily"))
        let states: [(String, VoiceDownload?)] = [("4-packs", nil), ("5-packs-downloading", VoiceDownload(want: .pack("spanish"), state: .running, received: 900_000, bytes: 1_566_720)),
                                                  ("6-packs-failed", VoiceDownload(want: .voice("bf_lily"), state: .failed, error: "Heron could not reach huggingface.co. Check your internet connection, then try again."))]
        for (name, download) in states {
            var next = sample
            next.download = download
            phone.preview.setVoicePacks([next])
            await phone.model.settings.loadVoice()
            try write(VoiceTab(model: phone.model).padding(24), name, size: CGSize(width: 720, height: 1_000), to: dir)
        }
        phone.preview.setVoicePacks([sample])
    }

    private func write(_ view: some View, _ name: String, size: CGSize, to dir: URL) throws {
        for dark in [false, true] {
            let theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: dark)
            let page = view.environment(\.colorScheme, dark ? .dark : .light).environment(\.heronTheme, theme).environment(\.heronSnapshotMode, true)
                .frame(width: size.width, height: size.height).background(theme.window)
            let rep = NSBitmapImageRep(cgImage: try Snapshot.renderHosted(page, size: size, dark: dark))
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            XCTAssertGreaterThan(png.count, 2_000, "it drew something")
            try png.write(to: dir.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
        }
    }
}
