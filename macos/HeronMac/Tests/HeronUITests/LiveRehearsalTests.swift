import AVFoundation
import XCTest
@testable import HeronCore
@testable import HeronUI

private actor TrialPipe: LivePracticeNetwork {
    enum Case: Sendable { case normal, changedPrice, disconnected, noUsage, timeout, delayed }
    let mode: Case
    private var log: [String] = []
    private var uploads: [Data] = []
    private let grant = String(repeating: "c", count: 64)

    init(_ mode: Case) { self.mode = mode }

    func history() -> ([String], [Data]) { (log, uploads) }

    func send(_ action: LivePracticeRequest) async throws -> LivePracticeReply {
        let reply: [String: Any]
        switch action {
        case .offer:
            log.append("offer")
            reply = ["status": "offered", "ticket": grant, "model": "gpt-live-1.2", "seconds": 30,
                     "reserve_micros": 30_000, "rate_micros": mode == .changedPrice ? 500_000 : 50_000]
        case .begin(let ticket):
            guard ticket == grant else { throw URLError(.badURL) }
            log.append("begin")
            reply = ["status": "ready", "left_ms": mode == .timeout ? 35 : 25_000]
        case .audio(let ticket, let seq, let pcm):
            guard ticket == grant, seq == uploads.count else { throw URLError(.badServerResponse) }
            log.append("audio")
            uploads.append(pcm)
            if mode == .disconnected { throw URLError(.networkConnectionLost) }
            if mode == .delayed { try await Task.sleep(for: .seconds(5)) }
            reply = ["status": "audio", "pcm": "AQA="]
        case .stop(let ticket):
            guard ticket == grant else { throw URLError(.badURL) }
            log.append("stop")
            reply = mode == .noUsage || mode == .disconnected
                ? ["status": "ended"]
                : ["status": "ended", "micros": 12_500, "audio_ms": 4500]
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(LivePracticeReply.self, from: JSONSerialization.data(withJSONObject: reply))
    }
}

@MainActor
private final class TrialRig: LivePracticeAudio {
    let pipe: TrialPipe
    var permission = true
    var permissionRequests = 0
    var lidIsShut = false
    var lockDuringClaim = false
    var available = true
    var claimed = false
    var claims = 0
    var released = 0
    var opened = 0
    var reads = 0
    var closed = false
    var heard: [Data] = []
    var interruptionCount = 0
    var locked: (@MainActor () -> Void)?
    var interrupted: (@MainActor @Sendable () -> Void)?

    init(_ mode: TrialPipe.Case = .normal) { pipe = TrialPipe(mode) }

    func rehearsal() -> LiveRehearsal {
        let access = LivePracticeAccess(claim: { lock in
            guard !self.claimed, self.available else { return false }
            self.claimed = true
            self.claims += 1
            self.locked = lock
            if self.lockDuringClaim { lock() }
            return true
        }, allowed: { self.available }, release: {
            self.claimed = false
            self.released += 1
        }, channel: { self.pipe })
        return LiveRehearsal(access: access, audio: self)
    }

    func requestPermission() async throws {
        permissionRequests += 1
        if lidIsShut { throw LiveAudioError.lidShut }
        guard permission else { throw LiveAudioError.microphone }
    }

    func open(interrupted: @escaping @MainActor @Sendable () -> Void) throws {
        opened += 1
        self.interrupted = interrupted
    }

    func read() throws -> Data {
        guard !closed else { throw LiveAudioError.unavailable }
        reads += 1
        return reads == 1 ? Data([1, 0]) : Data([2, 0])
    }

    func play(_ pcm: Data) throws {
        guard !closed else { throw LiveAudioError.unavailable }
        heard.append(pcm)
        if heard.count == 2 { interruptionCount += 1 }
    }

    func close() { closed = true }
}

@MainActor
final class LiveRehearsalTests: XCTestCase {
    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<500 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(4))
        }
        XCTFail("Live rehearsal did not reach the expected state", file: file, line: line)
    }

    func testConsentAndPermissionMustPrecedeAnyNetworkOrOpenMicrophone() async {
        let rig = TrialRig()
        let trial = rig.rehearsal()
        trial.begin()
        XCTAssertEqual(trial.phase, .consent)
        XCTAssertEqual(rig.claims, 0)
        rig.permission = false
        trial.consent = true
        trial.begin()
        await waitUntil { trial.phase == .ended }
        let (requests, _) = await rig.pipe.history()
        XCTAssertTrue(requests.isEmpty)
        XCTAssertEqual(rig.opened, 0)
        XCTAssertEqual(rig.released, 1)
        XCTAssertTrue(trial.message.contains("permission"))
    }

    func testAShutLidIsSaidBeforeAnythingIsPaidFor() async {
        let rig = TrialRig()
        rig.lidIsShut = true
        let trial = rig.rehearsal()
        trial.consent = true
        trial.begin()
        await waitUntil { trial.phase == .ended }
        let (requests, _) = await rig.pipe.history()
        XCTAssertTrue(requests.isEmpty)
        XCTAssertTrue(trial.message.contains("lid is closed"), trial.message)
    }

    func testLockDuringVoiceClaimReleasesItBeforeRequestingPermission() async {
        let rig = TrialRig()
        rig.lockDuringClaim = true
        let trial = rig.rehearsal()
        trial.consent = true
        trial.begin()
        XCTAssertEqual(trial.phase, .ended)
        XCTAssertFalse(rig.claimed)
        XCTAssertEqual(rig.released, 1)
        XCTAssertEqual(rig.permissionRequests, 0)
        XCTAssertEqual(rig.opened, 0)
        let (requests, _) = await rig.pipe.history()
        XCTAssertTrue(requests.isEmpty)
    }

    func testLossOfAccessBeforePermissionDoesNotOpenTheMicrophone() async {
        let rig = TrialRig()
        let trial = rig.rehearsal()
        trial.consent = true
        trial.begin()
        rig.available = false
        await waitUntil { trial.phase == .ended }
        XCTAssertEqual(rig.permissionRequests, 0)
        XCTAssertEqual(rig.opened, 0)
        XCTAssertEqual(rig.released, 1)
        let (requests, _) = await rig.pipe.history()
        XCTAssertTrue(requests.isEmpty)
    }

    func testPriceChangesDenySessionCreation() async {
        let rig = TrialRig(.changedPrice)
        let trial = rig.rehearsal()
        trial.consent = true
        trial.begin()
        await waitUntil { trial.phase == .ended }
        let (requests, _) = await rig.pipe.history()
        XCTAssertEqual(requests, ["offer"])
        XCTAssertEqual(rig.opened, 0)
        XCTAssertTrue(trial.message.contains("price"))
    }

    func testInterruptionKeepsTheCorrectionAndMuteImmediatelyClosesBothDirections() async {
        let rig = TrialRig()
        let trial = rig.rehearsal()
        trial.consent = true
        trial.begin()
        trial.begin()
        await waitUntil { rig.heard.count >= 2 }
        trial.stop()
        trial.stop()
        XCTAssertTrue(rig.closed)
        XCTAssertFalse(rig.claimed)
        await waitUntil { trial.phase == .ended }
        let (requests, uploads) = await rig.pipe.history()
        XCTAssertEqual(requests.prefix(2), ["offer", "begin"])
        XCTAssertEqual(requests.last, "stop")
        XCTAssertEqual(requests.filter { $0 == "stop" }.count, 1)
        XCTAssertEqual(uploads.prefix(2), [Data([1, 0]), Data([2, 0])])
        XCTAssertEqual(rig.heard.first, Data([1, 0]))
        XCTAssertEqual(rig.claims, 1)
        XCTAssertEqual(rig.released, 1)
        XCTAssertEqual(trial.interruptions, 1)
        XCTAssertTrue(trial.receipt.contains("0.01250"))
        trial.consent = true
        trial.begin()
        XCTAssertEqual(rig.claims, 1)
    }

    func testLockDeviceChangeOrLossOfFocusCancelPendingAudio() async {
        for change in 0..<3 {
            let rig = TrialRig(.delayed)
            let trial = rig.rehearsal()
            trial.consent = true
            trial.begin()
            await waitUntil { rig.reads == 1 }
            switch change {
            case 0: rig.locked?()
            case 1: rig.interrupted?()
            default: trial.stop()
            }
            XCTAssertTrue(rig.closed)
            await waitUntil { trial.phase == .ended }
            let (requests, _) = await rig.pipe.history()
            XCTAssertEqual(requests.last, "stop")
            XCTAssertEqual(rig.released, 1)
            XCTAssertTrue(rig.heard.isEmpty)
        }
    }

    func testUnknownUsageAndDisconnectNeverSayFreeOrRetry() async {
        for mode in [TrialPipe.Case.disconnected, .noUsage] {
            let rig = TrialRig(mode)
            let trial = rig.rehearsal()
            trial.consent = true
            trial.begin()
            await waitUntil { rig.reads > 0 }
            if mode == .noUsage { trial.stop() }
            await waitUntil { trial.phase == .ended }
            let (requests, _) = await rig.pipe.history()
            XCTAssertEqual(requests.filter { $0 == "begin" }.count, 1)
            XCTAssertEqual(requests.last, "stop")
            XCTAssertTrue(trial.receipt.contains("$0.03"))
            XCTAssertTrue(trial.receipt.contains("unavailable"))
            XCTAssertTrue(rig.closed)
        }
    }

    func testTimeoutAndCompetingRecorderStopWithoutSendingAnyMoreAudio() async {
        for mode in [TrialPipe.Case.timeout, .normal] {
            let rig = TrialRig(mode)
            let trial = rig.rehearsal()
            trial.consent = true
            trial.begin()
            if mode == .normal {
                await waitUntil { trial.phase == .active }
                rig.available = false
            }
            await waitUntil { trial.phase == .ended }
            let (requests, _) = await rig.pipe.history()
            XCTAssertEqual(requests, ["offer", "begin", "stop"])
            XCTAssertTrue(rig.closed)
            XCTAssertEqual(rig.released, 1)
        }
    }

    func testExclusiveVoiceLeaseAndLockWatcher() async {
        let capture = FakeTalkCapture()
        let watcher = FakeSessionWatcher()
        let voice = VoiceStore(capture: capture, watcher: watcher)
        let first = UUID()
        var locked = false
        XCTAssertTrue(voice.claimLivePractice(first) { locked = true })
        XCTAssertFalse(voice.claimLivePractice(UUID()) {})
        await voice.toggle()
        let call = await voice.startCall()
        XCTAssertFalse(call)
        XCTAssertEqual(capture.starts, 0)
        voice.releaseLivePractice(UUID())
        XCTAssertFalse(voice.canRehearse)
        watcher.fire(locked: true)
        XCTAssertTrue(locked)
        voice.releaseLivePractice(first)
        XCTAssertTrue(voice.canRehearse)
        XCTAssertFalse(watcher.isWatching)
    }

    func testOtherAudioInputsAndUnknownDeviceStateFailClosed() {
        func exclusive(_ objects: [UInt32]?, otherInput: UInt32? = 1, otherPID: Int32? = 2) -> Bool {
            CoreAudioProcessList.microphoneIsExclusive(to: 1, objects: { objects },
                                                        input: { $0 == 10 ? 1 : otherInput },
                                                        pid: { $0 == 10 ? 1 : otherPID })
        }
        XCTAssertTrue(exclusive([]))
        XCTAssertTrue(exclusive([10]))
        XCTAssertTrue(exclusive([10, 20], otherInput: 0, otherPID: nil))
        XCTAssertFalse(exclusive([10, 20]))
        XCTAssertFalse(exclusive([10, 20], otherPID: nil))
        XCTAssertFalse(exclusive([10, 20], otherInput: nil))
        XCTAssertFalse(exclusive(nil))
        func meter(_ bundleID: String?) -> Bool {
            CoreAudioProcessList.microphoneIsExclusive(to: 1, objects: { [20] }, input: { _ in 1 }, pid: { _ in 2 }, bundleID: { _ in bundleID })
        }
        XCTAssertTrue(meter("com.apple.MediaRemoteUIService"), "it reads what plays, not the microphone")
        XCTAssertFalse(meter("com.example.recorder"))
    }

    func testAnAppThatQuitsDuringTheCheckIsNotTakenForTheMicrophone() {
        func exclusive(then later: [UInt32]?) -> Bool {
            var lists: [[UInt32]?] = [[10, 20], later]
            return CoreAudioProcessList.microphoneIsExclusive(to: 1, objects: { lists.removeFirst() },
                                                              input: { $0 == 10 ? 1 : nil }, pid: { $0 == 10 ? 1 : nil })
        }
        XCTAssertTrue(exclusive(then: [10]))
        XCTAssertFalse(exclusive(then: [10, 20]))
        XCTAssertFalse(exclusive(then: nil))
    }

    func testPCMInterruptionCutsTheSpeakerTailAndKeepsMicrophoneSamples() throws {
        let source = RehearsalBuffer()
        let input = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: SharedAudioEngine.playbackFormat, frameCapacity: 480))
        input.frameLength = input.frameCapacity
        let channel = try XCTUnwrap(input.floatChannelData?[0])
        channel.update(repeating: 0.5, count: 480)
        XCTAssertTrue(source.capture(input))
        XCTAssertTrue(source.suppressOutput)
        let bytes = try source.read()
        XCTAssertEqual(bytes.count, 960)
        XCTAssertEqual(Array(bytes.prefix(2)), [0, 64])
        let playback = try RehearsalBuffer.playback(bytes)
        XCTAssertEqual(playback.first, 0.5)
        channel.update(repeating: 0, count: 480)
        for _ in 0..<9 { XCTAssertFalse(source.capture(input)) }
        XCTAssertFalse(source.suppressOutput)
        source.close()
        XCTAssertFalse(source.capture(input))
        XCTAssertThrowsError(try source.read())
        XCTAssertThrowsError(try RehearsalBuffer.playback(Data([1])))
    }

    func testMalformedOrOversizedAudioStopsCapture() throws {
        for value in [Float.nan, 0.1] {
            let source = RehearsalBuffer()
            let input = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: SharedAudioEngine.playbackFormat, frameCapacity: 8000))
            input.frameLength = input.frameCapacity
            let samples = try XCTUnwrap(input.floatChannelData?[0])
            samples.update(repeating: value, count: 8000)
            _ = source.capture(input)
            _ = source.capture(input)
            XCTAssertThrowsError(try source.read())
            XCTAssertTrue(source.suppressOutput)
        }
    }
}
