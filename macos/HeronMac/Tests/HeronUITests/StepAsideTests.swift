import XCTest
import HeronCore
@testable import HeronUI

/// Heron keeps out of the way of what other apps do with the speakers, the microphone and the camera.
@MainActor
final class StepAsideTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_795_003_200)
    private let airPods = SoundSetup.Microphone(id: 7, disturbs: true)
    private let desk = SoundSetup.Microphone(id: 3, disturbs: false)

    override func tearDown() {
        TestDefaults.removeAll()
        super.tearDown()
    }

    private func client() -> PreviewCoreClient {
        PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: now)
    }

    private func waitUntil(_ what: String, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async {
        for _ in 0..<2_500 {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTFail("Timed out waiting for \(what)", file: file, line: line)
    }

    private final class Poster: NotificationPosting {
        var bodies: [String] = []
        func post(_ note: OwnerNote) { bodies.append(note.body) }
        func withdraw(_ identifier: String) {}
    }

    // MARK: Showing things by itself

    func test_nothingOpensByItselfWhileOthersMaySeeTheScreen() {
        let rig = LinkRig(preview: client(), now: now), list = FakeAudioProcessList()
        XCTAssertFalse(rig.store.othersMaySeeTheScreen(list), "nothing else runs")
        list.all = [AudioProcess(pid: 1, bundleID: "com.apple.Music", runningInput: false, runningOutput: true),
                    AudioProcess(pid: ProcessInfo.processInfo.processIdentifier, bundleID: nil, runningInput: true, runningOutput: true)]
        XCTAssertFalse(rig.store.othersMaySeeTheScreen(list), "music and Heron's own microphone are no call")
        rig.mac.cameraTaken = true
        XCTAssertTrue(rig.store.othersMaySeeTheScreen(list))
        rig.mac.cameraTaken = false
        list.all = [AudioProcess(pid: 1, bundleID: "us.zoom.xos", runningInput: true, runningOutput: false)]
        XCTAssertTrue(rig.store.othersMaySeeTheScreen(list))
        list.all = nil
        XCTAssertTrue(rig.store.othersMaySeeTheScreen(list), "macOS can't say")
    }

    // MARK: Which microphone

    func test_handsFreeListeningNeverLowersOtherSound() {
        for othersPlay in [false, true] {
            XCTAssertEqual(SoundSetup(chosen: desk, builtIn: 1, othersPlay: othersPlay).choice(for: .desk), .direct(3),
                           "no voice processing: a video can start at any moment")
            XCTAssertEqual(SoundSetup(chosen: airPods, builtIn: 1, othersPlay: othersPlay).choice(for: .desk), .direct(1),
                           "a wireless headset stays at music quality")
            XCTAssertEqual(SoundSetup(chosen: airPods, builtIn: nil, othersPlay: othersPlay).choice(for: .desk), .unavailable)
        }
        XCTAssertEqual(SoundSetup(chosen: nil, builtIn: 1, othersPlay: false).choice(for: .desk), .direct(1))
        XCTAssertEqual(SoundSetup(chosen: nil, builtIn: nil, othersPlay: false).choice(for: .desk), .unavailable)
    }

    func test_aConversationSparesTheHeadsetOnlyWhileSomethingPlays() {
        XCTAssertEqual(SoundSetup(chosen: airPods, builtIn: 1, othersPlay: true).choice(for: .conversation), .direct(1))
        XCTAssertEqual(SoundSetup(chosen: airPods, builtIn: 1, othersPlay: false).choice(for: .conversation), .echoCancelled)
        XCTAssertEqual(SoundSetup(chosen: airPods, builtIn: nil, othersPlay: true).choice(for: .conversation), .echoCancelled,
                       "with the lid shut there is no other microphone, and the owner asked to talk")
        XCTAssertEqual(SoundSetup(chosen: desk, builtIn: 1, othersPlay: true).choice(for: .conversation), .echoCancelled)
    }

    func test_aShutLidsMicrophoneIsNeverOpened() {
        let shut = SoundSetup.Microphone(id: 1, disturbs: false, isShut: true)
        for use in [MicrophoneUse.desk, .conversation] {
            XCTAssertEqual(SoundSetup(chosen: shut, builtIn: nil, othersPlay: false).choice(for: use), .lidShut, "it would only hear silence")
        }
        XCTAssertEqual(SoundSetup(chosen: desk, builtIn: nil, othersPlay: false).choice(for: .desk), .direct(3),
                       "a microphone on the desk works with the lid shut")
    }

    func test_settingsSayWhetherHeronSeesAndHears() async {
        let rig = LinkRig(preview: client(), now: now)
        XCTAssertNil(rig.store.sensesLine)
        await rig.turnLinkOn()
        XCTAssertEqual(rig.store.sensesLine, "Heron listens once it sees someone at the desk.")
        rig.source.see(1)
        await waitUntil("the microphone opens") { rig.capture.isRunning }
        XCTAssertEqual(rig.store.sensesLine, "Heron can see and hear you.")
        rig.mac.cameraTaken = true
        rig.store.tick()
        XCTAssertEqual(rig.store.sensesLine, AgentLinkStore.steppingAsideLine)
        rig.source.failure = PresenceSourceError("This Mac has no camera Heron can use.")
        rig.mac.cameraTaken = false
        rig.store.tick()
        XCTAssertEqual(rig.store.sensesLine, "Heron can’t see you, so it doesn’t listen either. This Mac has no camera Heron can use.")
        await rig.store.setPaused(true)
        XCTAssertNil(rig.store.sensesLine)
    }

    func test_onlyOtherAppsCountAsSound() {
        func app(_ pid: Int32, playing: Bool) -> AudioProcess { AudioProcess(pid: pid, bundleID: nil, runningInput: false, runningOutput: playing) }
        XCTAssertTrue(OtherSound.isPlaying([app(10, playing: false), app(11, playing: true)], ownPID: 10))
        XCTAssertFalse(OtherSound.isPlaying([app(10, playing: true), app(11, playing: false)], ownPID: 10))
    }

    func test_aNewHeadsetReopensTheMicrophone() {
        let rig = LinkRig(preview: client(), now: now)
        rig.listener.start()
        rig.listener.setPresent(true)
        rig.listener.tick()
        XCTAssertEqual(rig.capture.startCount, 1)
        rig.capture.needsReopening = true
        rig.listener.tick()
        XCTAssertTrue(rig.capture.isRunning)
        XCTAssertEqual(rig.capture.stopCount, 1)
        XCTAssertEqual(rig.capture.startCount, 2)
    }

    func test_talkSaysTheHeadsetKeepsItsSound() async {
        let capture = FakeTalkCapture()
        capture.echoCancellationProblem = SharedAudioEngine.headsetSpared
        let voice = VoiceStore(capture: capture)
        await voice.toggle()
        XCTAssertEqual(voice.echoLine, "Heron listens through the Mac's own microphone, so your headset keeps its sound quality.")
        XCTAssertTrue(voice.sparesHeadset, "shown as a note, not as a fault")
        await voice.toggle()
        capture.echoCancellationProblem = "no input device"
        await voice.toggle()
        XCTAssertFalse(voice.sparesHeadset)
    }

    // MARK: Camera

    func test_theCameraIsLeftToAnotherAppAndTakenBack() async {
        let rig = LinkRig(preview: client(), now: now)
        await rig.turnLinkOn()
        rig.source.see(1)
        await waitUntil("the microphone opens") { rig.capture.isRunning }
        rig.mac.cameraTaken = true
        rig.store.tick()
        XCTAssertFalse(rig.source.isOpen)
        XCTAssertFalse(rig.capture.isRunning, "nobody can be seen, so nothing is listened to")
        XCTAssertEqual(rig.store.status, .steppingAside)
        // It stays closed for as long as that lasts, through a pause too.
        rig.clock.now = 60_000
        rig.store.tick()
        await rig.store.setPaused(true)
        await rig.store.setPaused(false)
        XCTAssertEqual(rig.source.startCount, 1)

        rig.mac.cameraTaken = false
        rig.store.tick()
        XCTAssertTrue(rig.source.isOpen)
        XCTAssertEqual(rig.store.status, .watching)
        rig.source.see(1)
        await waitUntil("the microphone opens again") { rig.capture.isRunning }
    }

    func test_aCameraInUseIsNotOpenedAtAll() async {
        let rig = LinkRig(preview: client(), now: now)
        rig.mac.cameraTaken = true
        await rig.turnLinkOn()
        XCTAssertEqual(rig.source.startCount, 0)
        rig.mac.cameraTaken = false
        rig.store.tick()
        XCTAssertTrue(rig.source.isOpen)
    }

    func test_aCallClosesTheCameraToo() async {
        let rig = LinkRig(preview: client(), now: now)
        await rig.turnLinkOn()
        rig.calls.inCall = true
        rig.store.tick()
        XCTAssertFalse(rig.source.isOpen)
        XCTAssertEqual(rig.listener.state, .pausedForCall)
        rig.calls.inCall = false
        rig.store.tick()
        XCTAssertTrue(rig.source.isOpen)
    }

    // MARK: Speakers

    func test_whatHeronWouldSayUnaskedIsShownWhileSomethingPlays() async {
        let preview = client()
        let rig = LinkRig(preview: preview, now: now)
        let poster = Poster()
        let model = AppModel(client: preview, notifier: poster, audio: rig.audio, capture: FakeTalkCapture(), link: rig.store, now: { self.now })
        await rig.turnLinkOn()
        rig.mac.playing = true
        model.route(CoreEvent(seq: 1, kind: .speak(kind: "meeting", key: "meeting:a", text: "Your meeting starts in 5 minutes. It is Layoffs.", line: "Your meeting starts in 5 minutes.")))
        XCTAssertEqual(poster.bodies, ["Your meeting starts in 5 minutes."], "without the name: a notification can be on a shared screen")
        rig.mac.playing = false
        rig.calls.inCall = true
        rig.store.tick()
        model.route(CoreEvent(seq: 2, kind: .speak(kind: "urgent", key: "mail:1", text: "You have an urgent email.", line: "You have an urgent email.")))
        XCTAssertEqual(poster.bodies.count, 2, "nor on a call")
        rig.calls.inCall = false
        rig.store.tick()
        model.route(CoreEvent(seq: 3, kind: .speak(kind: "brief", key: "brief:today", text: "Good morning.")))
        await waitUntil("the alert in a quiet moment") { !preview.speakRequests.isEmpty }
        XCTAssertEqual(preview.speakRequests.map(\.text), ["Good morning."])
        XCTAssertEqual(poster.bodies.count, 2)
    }

    func test_aNoticeShowsTheLineOfTheCoreAndNeverTheSpokenWords() async {
        let preview = client()
        let rig = LinkRig(preview: preview, now: now)
        let poster = Poster()
        let model = AppModel(client: preview, notifier: poster, audio: rig.audio, capture: FakeTalkCapture(), link: rig.store, now: { self.now })
        await rig.turnLinkOn()
        rig.mac.playing = true
        model.route(CoreEvent(seq: 1, kind: .speak(kind: "brief", key: "brief:a", text: "Good morning. You have 3 open tasks.", line: "Good morning, your brief is on screen.")))
        XCTAssertEqual(poster.bodies, ["Good morning, your brief is on screen."])
        model.route(CoreEvent(seq: 2, kind: .speak(kind: "meeting", key: "meeting:a", text: "Your meeting starts in 3 minutes. It is Layoffs.")))
        XCTAssertEqual(poster.bodies.count, 1, "without a line there is nothing that may be shown")
    }

    func test_aVideoIsNotTakenForAFollowUp() async {
        let preview = client()
        let rig = LinkRig(preview: preview, now: now)
        await rig.turnLinkOn()
        await rig.audio.speak("Hello there.")
        XCTAssertNotNil(rig.audio.lastPlaybackEndMs)
        rig.clock.now = 3_000
        rig.source.see(1)
        await waitUntil("the microphone opens") { rig.capture.isRunning }
        rig.mac.playing = true
        rig.capture.hear(HeardPhrase(words: "Heron, what's on today?"))
        await waitUntil("the phrase") { !preview.sentUtterances.isEmpty }
        let first = preview.sentUtterances.first?.utterance
        XCTAssertEqual(first?.othersPlaying, true)
        XCTAssertEqual(first?.lastPlaybackEndMs, rig.audio.lastPlaybackEndMs, "the core's own echo check needs the true time")
        XCTAssertEqual(first?.overlapsPlayback, false)

        // The video stopped while the next phrase was being said, and that one still says so. The one after it does not.
        rig.mac.playing = false
        rig.clock.now = 4_500
        rig.capture.hear(HeardPhrase(words: "and tomorrow", startMs: 4_000))
        await waitUntil("the second phrase") { preview.sentUtterances.count == 2 }
        XCTAssertEqual(preview.sentUtterances.last?.utterance.othersPlaying, true)
        rig.clock.now = 9_000
        rig.capture.hear(HeardPhrase(words: "and Friday", startMs: 8_000))
        await waitUntil("the third phrase") { preview.sentUtterances.count == 3 }
        XCTAssertEqual(preview.sentUtterances.last?.utterance.othersPlaying, false)
        // A Mac that can't say counts as playing.
        rig.mac.playing = nil
        rig.capture.hear(HeardPhrase(words: "and Saturday", startMs: 8_900))
        await waitUntil("the fourth phrase") { preview.sentUtterances.count == 4 }
        XCTAssertEqual(preview.sentUtterances.last?.utterance.othersPlaying, true)
    }

    func test_aPhraseSaysWhetherItOverlappedHeronsVoice() async {
        let preview = client()
        let rig = LinkRig(preview: preview, now: now)
        rig.listener.start()
        rig.listener.setPresent(true)
        rig.engine.holdPlayback()
        rig.audio.enqueue("Something long to say.")
        await waitUntil("Heron to speak") { rig.audio.isSpeaking }
        rig.clock.now = 3_000
        rig.capture.hear(HeardPhrase(words: "heron wait", startMs: 2_500))
        await waitUntil("the phrase over it") { preview.sentUtterances.count == 1 }
        XCTAssertEqual(preview.sentUtterances.last?.utterance.overlapsPlayback, true)
        rig.engine.releaseHeld()
        await waitUntil("Heron to finish") { !rig.audio.isSpeaking }
        // Shorter than the margin, and begun just before Heron finished: still over its voice.
        rig.clock.now = 3_050
        rig.capture.hear(HeardPhrase(words: "heron no", startMs: 2_900))
        await waitUntil("the short phrase") { preview.sentUtterances.count == 2 }
        XCTAssertEqual(preview.sentUtterances.last?.utterance.overlapsPlayback, true)
        // Answered 100 ms after Heron fell silent: inside the margin, but not over its voice.
        rig.clock.now = 4_000
        rig.capture.hear(HeardPhrase(words: "yes please", startMs: 3_100))
        await waitUntil("the quick answer") { preview.sentUtterances.count == 3 }
        XCTAssertEqual(preview.sentUtterances.last?.utterance.heronSpeaking, true)
        XCTAssertEqual(preview.sentUtterances.last?.utterance.overlapsPlayback, false)
    }
}
