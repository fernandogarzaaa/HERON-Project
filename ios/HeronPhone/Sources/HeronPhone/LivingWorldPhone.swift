import AVFoundation
import Foundation
import HeronGlance
import HeronPlaces

#if canImport(AppIntents)
import AppIntents
#endif
#if canImport(WidgetKit) && os(iOS)
import WidgetKit
#endif

/// Local focus session on the phone, with a snapshot the widgets read. Demo and offline stay on this phone.
@MainActor
final class PhoneFocus {
    static let shared = PhoneFocus()
    private(set) var session = FocusSession()
    private(set) var lastSnapshot = LivingWorldSnapshot.quiet
    private var briefing = ""
    private var waiting = 0
    private var ticking: Task<Void, Never>?
    var onChange: () -> Void = {}
    var store: LivingWorldStore? = LivingWorldStore()
    /// WidgetKit and Live Activity reloads. Tests replace this to count calls.
    var reloadSurfaces: (LivingWorldSnapshot) -> Void = PhoneFocus.reloadLivingWorldSurfaces

    init() {
        if let kept = store?.read() {
            lastSnapshot = kept
            briefing = kept.briefing
            waiting = kept.waiting
            session.apply(FocusWire(phase: FocusPhase(rawValue: kept.phase) ?? .idle, remaining: kept.remaining,
                                    workSeconds: FocusDuration.pomodoro.workSeconds, breakSeconds: FocusDuration.pomodoro.breakSeconds))
            if session.phase == .focusing || session.phase == .breakTime { run() }
        }
    }

    func start() {
        session.start()
        run()
        publish(reloadWidgets: true)
    }

    func pause() { session.pause(); publish(reloadWidgets: true) }
    func resume() { session.resume(); run(); publish(reloadWidgets: true) }
    func reset() { ticking?.cancel(); session.reset(); publish(reloadWidgets: true) }

    func takeBreak() {
        if session.phase == .idle { session.start() }
        if session.phase == .focusing {
            session.remaining = 0
            session.tick()
        }
        run()
        publish(reloadWidgets: true)
    }

    func hear(_ wire: FocusWire) {
        session.apply(wire)
        if session.phase == .focusing || session.phase == .breakTime { run() }
        publish(reloadWidgets: true)
    }

    /// One clock step, used by the timer and by tests.
    func step() {
        session.tick()
        publish()
    }

    private func run() {
        ticking?.cancel()
        ticking = Task { [weak self] in
            while let self, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                self.step()
                if self.session.phase == .idle || self.session.phase == .paused || self.session.phase == .finished { return }
            }
        }
    }

    /// `briefing` and `waiting` stay until a caller passes new values. A tick never clears them.
    /// The App Group snapshot keeps a generic briefing line, never calendar or task titles.
    /// Widget and Live Activity reloads run on session boundaries and when phase, briefing, or
    /// waiting change. One-second ticks only refresh `lastSnapshot`, the App Group file, and `onChange`.
    func publish(briefing: String? = nil, waiting: Int? = nil, reloadWidgets: Bool = false) {
        if let briefing { self.briefing = briefing.isEmpty ? "" : "Morning briefing" }
        if let waiting { self.waiting = waiting }
        let snapshot = LivingWorldSnapshot(phase: session.phase.rawValue, remaining: session.remaining, clock: session.clock,
                                           mood: session.cue.mood, briefing: self.briefing, waiting: self.waiting)
        let surfacesChanged = reloadWidgets
            || snapshot.phase != lastSnapshot.phase
            || snapshot.briefing != lastSnapshot.briefing
            || snapshot.waiting != lastSnapshot.waiting
        lastSnapshot = snapshot
        _ = store?.write(snapshot)
        onChange()
        if surfacesChanged { reloadSurfaces(snapshot) }
    }

    static func reloadLivingWorldSurfaces(_ snapshot: LivingWorldSnapshot) {
        #if os(iOS)
        LivingWorldCards.keep(snapshot)
        #endif
        #if canImport(WidgetKit) && os(iOS)
        WidgetCenter.shared.reloadTimelines(ofKind: "heron.living")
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
    public static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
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
    public static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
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
    public static var openAppWhenRun = true
    public static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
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
    public static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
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
