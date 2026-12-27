import AVFoundation
import Foundation
import HeronGlance
import HeronPlaces

#if canImport(AppIntents)
import AppIntents
#endif

/// Local focus session on the phone, with a snapshot the widgets read. Demo and offline stay on this phone.
@MainActor
final class PhoneFocus {
    static let shared = PhoneFocus()
    private(set) var session = FocusSession()
    private var ticking: Task<Void, Never>?
    var onChange: () -> Void = {}

    func start() {
        session.start()
        run()
        publish()
    }

    func pause() { session.pause(); publish() }
    func resume() { session.resume(); run(); publish() }
    func reset() { ticking?.cancel(); session.reset(); publish() }

    func takeBreak() {
        if session.phase == .idle { session.start() }
        if session.phase == .focusing {
            session.remaining = 0
            session.tick()
        }
        run()
        publish()
    }

    func hear(_ wire: FocusWire) {
        session.apply(wire)
        if session.phase == .focusing || session.phase == .breakTime { run() }
        publish()
    }

    private func run() {
        ticking?.cancel()
        ticking = Task { [weak self] in
            while let self, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                self.session.tick()
                self.publish()
                if self.session.phase == .idle || self.session.phase == .paused || self.session.phase == .finished { return }
            }
        }
    }

    func publish(briefing: String = "", waiting: Int = 0) {
        let snapshot = LivingWorldSnapshot(phase: session.phase.rawValue, remaining: session.remaining, clock: session.clock,
                                           mood: session.cue.mood, briefing: briefing, waiting: waiting)
        _ = LivingWorldStore()?.write(snapshot)
        onChange()
        #if os(iOS)
        LivingWorldCards.keep(snapshot)
        #endif
    }
}

#if os(iOS) && canImport(ActivityKit)
import ActivityKit

@MainActor
enum LivingWorldCards {
    static func keep(_ snapshot: LivingWorldSnapshot) {
        let state = HeronLiveActivityAttributes.ContentState(HeronLiveActivityState(snapshot))
        if snapshot.phase == "idle" || snapshot.phase == "finished" {
            for activity in Activity<HeronLiveActivityAttributes>.activities {
                Task { await activity.end(ActivityContent(state: state, staleDate: nil), dismissalPolicy: .immediate) }
            }
            return
        }
        if let current = Activity<HeronLiveActivityAttributes>.activities.first {
            Task { await current.update(ActivityContent(state: state, staleDate: Date().addingTimeInterval(60))) }
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        _ = try? Activity.request(attributes: HeronLiveActivityAttributes(), content: ActivityContent(state: state, staleDate: Date().addingTimeInterval(60)))
    }
}
#endif

#if os(iOS) && canImport(AppIntents)
@available(iOS 17.0, *)
public struct PhoneStartFocusIntent: AppIntent {
    public static var title: LocalizedStringResource = "Start Focus Session"
    public static var description = IntentDescription("Starts a 25-minute focus session with Heron.")
    public static var openAppWhenRun = true
    public init() {}
    @MainActor
    public func perform() async throws -> some IntentResult {
        PhoneFocus.shared.start()
        return .result()
    }
}

@available(iOS 17.0, *)
public struct PhoneMorningBriefingIntent: AppIntent {
    public static var title: LocalizedStringResource = "Morning Briefing"
    public static var description = IntentDescription("Shows today's morning briefing.")
    public static var openAppWhenRun = true
    public init() {}
    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let words = PhoneBriefing.compose(model: Stage.shared.model)
        return .result(dialog: IntentDialog(stringLiteral: words))
    }
}

@available(iOS 17.0, *)
public struct PhoneCheckInboxIntent: AppIntent {
    public static var title: LocalizedStringResource = "Check Inbox"
    public static var description = IntentDescription("Says how many things wait for your answer.")
    public init() {}
    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let waiting = Stage.shared.model.needs.count
        let words = waiting == 0 ? "Nothing needs your answer." : waiting == 1 ? "One thing needs your answer." : "\(waiting) things need your answer."
        return .result(dialog: IntentDialog(stringLiteral: words))
    }
}

@available(iOS 17.0, *)
public struct PhoneAskHeronIntent: AppIntent {
    public static var title: LocalizedStringResource = "Ask Heron"
    public static var description = IntentDescription("Opens Heron to ask something.")
    public static var openAppWhenRun = true
    public init() {}
    @MainActor
    public func perform() async throws -> some IntentResult {
        Stage.shared.wanted = "heron"
        return .result()
    }
}
#endif

enum PhoneSpeech {
    #if os(iOS)
    private static let speaker = AVSpeechSynthesizer()
    #endif

    static func say(_ words: String) {
        #if os(iOS)
        speaker.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: words)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        speaker.speak(utterance)
        #endif
    }
}

enum PhoneBriefing {
    @MainActor
    static func compose(model: PhoneModel) -> String {
        MorningBriefing.compose(
            events: model.today.events.map(\.title),
            tasks: model.today.dueTasks.map(\.title),
            mail: model.today.newMail,
            waiting: model.needs.count
        ).spoken
    }
}
