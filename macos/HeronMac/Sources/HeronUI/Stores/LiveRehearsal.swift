import AppKit
import Foundation
import HeronCore
import Observation

protocol LivePracticeNetwork: Sendable {
    func send(_ action: LivePracticeRequest) async throws -> LivePracticeReply
}

extension LivePracticeChannel: LivePracticeNetwork {}

@MainActor
struct LivePracticeAccess {
    var claim: (@escaping @MainActor () -> Void) -> Bool
    var allowed: () -> Bool
    var release: () -> Void
    var channel: @MainActor () async throws -> any LivePracticeNetwork

    static func mac(_ model: AppModel) -> Self {
        let id = UUID()
        let processes = CoreAudioProcessList()
        let safe = {
            model.coreStatus == .running && !model.showsRiskNoticeSheet && !model.showsSetup
                && NSApplication.shared.isActive && !model.link.isLocked && !model.practice.isActive
                && !model.call.isOn && !model.call.isConnecting && model.incoming.ringing == nil
                && model.calls.live.isEmpty && !model.calls.isJoining && !model.show.isShowing
                && processes.microphoneIsExclusive(to: ProcessInfo.processInfo.processIdentifier)
        }
        return Self(claim: { onLock in
            guard safe(), model.voice.claimLivePractice(id, onLock: onLock) else { return false }
            model.audio.beginPractice()
            model.link.talkOpened(true)
            return true
        }, allowed: {
            safe() && !model.link.listener.isCapturing && !model.voice.microphoneIsOn
        }, release: {
            model.audio.endPractice()
            model.voice.releaseLivePractice(id)
            model.link.talkOpened(false)
        }, channel: {
            try await model.client.livePracticeChannel()
        })
    }
}

@Observable
@MainActor
final class LiveRehearsal {
    enum Phase: Equatable {
        case consent, permission, connecting, active, stopping, ended
    }

    private(set) var phase: Phase = .consent
    private(set) var secondsLeft = LivePracticeRequest.seconds
    private(set) var message = ""
    private(set) var receipt = ""
    private(set) var interruptions = 0
    var consent = false

    private let access: LivePracticeAccess
    private let audio: any LivePracticeAudio
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var deadline: Task<Void, Never>?
    @ObservationIgnored private var channel: (any LivePracticeNetwork)?
    @ObservationIgnored private var ticket: String?
    @ObservationIgnored private var ownsVoice = false

    init(access: LivePracticeAccess, audio: any LivePracticeAudio) {
        self.access = access
        self.audio = audio
    }

    func begin() {
        guard consent, phase == .consent else { return }
        consent = false
        phase = .permission
        guard access.claim({ [weak self] in self?.end("Live rehearsal stopped when the Mac locked.") }) else {
            end("Finish other calls, recording and microphone use first, then try again.")
            return
        }
        guard phase == .permission else {
            access.release()
            return
        }
        ownsVoice = true
        work = Task { [weak self] in await self?.run() }
    }

    func stop() {
        end("Live rehearsal stopped.")
    }

    private func check() throws {
        try Task.checkCancellation()
        guard ownsVoice, access.allowed() else { throw LiveAudioError.unavailable }
    }

    private func run() async {
        do {
            try check()
            try await audio.requestPermission()
            try check()
            phase = .connecting
            let link = try await access.channel()
            try check()
            let offer = try await link.send(.offer)
            try check()
            guard let ticket = offer.validOffer else {
                throw CoreError.failed("The live rehearsal price or duration changed. Update this Mac before trying again.")
            }
            self.channel = link
            self.ticket = ticket
            let started = try await link.send(.begin(ticket: ticket))
            try check()
            if started.status == .ended {
                end(started.message ?? "The provider could not start this rehearsal.", received: started)
                return
            }
            guard started.status == .ready, let remaining = started.leftMs,
                  (1...LivePracticeRequest.seconds * 1000).contains(remaining) else {
                throw LiveAudioError.format
            }
            let until = ContinuousClock.now.advanced(by: .milliseconds(remaining))
            try audio.open { [weak self] in self?.end("The audio device changed. Live rehearsal stopped.") }
            try check()
            guard ContinuousClock.now < until else { throw LiveAudioError.stalled }
            phase = .active
            deadline = Task { [weak self] in
                do { try await Task.sleep(until: until, clock: .continuous) } catch { return }
                self?.end("Time is up. Live rehearsal ended.")
            }
            try await pump(link, ticket: ticket, until: until)
        } catch is CancellationError {
            end("Live rehearsal cancelled.")
        } catch CoreError.failed(let detail) {
            end(detail)
        } catch LiveAudioError.microphone {
            end("Microphone permission is required. You can still practice by typing.")
        } catch LiveAudioError.lidShut {
            end(VoiceSessionError.lidShut.message)
        } catch is LiveAudioError {
            end("The microphone or call state changed. Live rehearsal stopped.")
        } catch {
            end("The voice connection failed. Check your Mac audio settings and OpenAI access.")
        }
    }

    private func pump(_ link: any LivePracticeNetwork, ticket: String, until: ContinuousClock.Instant) async throws {
        var sequence = 0
        var lastInput = ContinuousClock.now
        while ContinuousClock.now < until {
            try await Task.sleep(for: .milliseconds(60))
            try check()
            let now = ContinuousClock.now
            guard now < until else { break }
            secondsLeft = Int(now.duration(to: until).components.seconds) + 1
            let data = try audio.read()
            guard !data.isEmpty else {
                if lastInput.duration(to: now) >= .milliseconds(800) { throw LiveAudioError.stalled }
                continue
            }
            lastInput = now
            let reply = try await link.send(.audio(ticket: ticket, sequence: sequence, pcm: data))
            try check()
            if reply.status == .ended {
                end(reply.message ?? "Live rehearsal stopped.", received: reply)
                return
            }
            guard reply.status == .audio, let pcm = reply.pcm else { throw LiveAudioError.format }
            guard ContinuousClock.now < until else { break }
            try audio.play(pcm)
            sequence += 1
            interruptions = audio.interruptionCount
        }
        end("Time is up. Live rehearsal ended.")
    }

    private func end(_ reason: String, received: LivePracticeReply? = nil) {
        guard phase != .consent, phase != .ended, phase != .stopping else { return }
        phase = .stopping
        message = reason
        work?.cancel()
        work = nil
        deadline?.cancel()
        deadline = nil
        audio.close()
        interruptions = audio.interruptionCount
        if ownsVoice {
            ownsVoice = false
            access.release()
        }
        guard let channel, let ticket else {
            finish(nil, attempted: false)
            return
        }
        self.ticket = nil
        self.channel = nil
        if let received {
            finish(received, attempted: true)
        } else {
            Task {
                let reply = try? await channel.send(.stop(ticket: ticket))
                finish(reply, attempted: true)
            }
        }
    }

    private func finish(_ reply: LivePracticeReply?, attempted: Bool) {
        if !attempted {
            receipt = "No live session started."
        } else if let reply, reply.status == .ended, let amount = reply.micros, amount >= 0 {
            if amount == 0 {
                receipt = "No live session started."
            } else if let ms = reply.audioMs {
                receipt = String(format: "%.2f seconds of live audio · estimated $%.5f",
                                 Double(ms) / 1000, Double(amount) / 1_000_000)
            }
        }
        if receipt.isEmpty {
            receipt = "Final usage unavailable. A $0.03 reservation may remain. Check Usage and your OpenAI account before retrying."
        }
        phase = .ended
    }
}
