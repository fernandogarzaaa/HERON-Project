import AVFoundation
import Foundation
import HeronGlance
import HeronPlaces
import Observation

#if canImport(AppIntents)
import AppIntents
#endif
#if canImport(WidgetKit) && os(iOS)
import WidgetKit
#endif

extension PhoneFocus {
    func clearContext() { publish(briefing: "", waiting: 0) }

    /// A computer switch clears its inbox and briefing before the idle snapshot is sent.
    func clear() {
        briefing = ""
        waiting = 0
        timer.forget()
        keepUnsent()
        write(at: now())
    }
}

/// The focus timer, shared with the computer, with a snapshot the widgets read. It runs on while the computer can't be
/// reached, and the demo's stays on this phone.
@MainActor
@Observable
final class PhoneFocus {
    static let shared = PhoneFocus(automatic: true, widgetStore: { LivingWorldStore() }, activity: { snapshot in
        #if os(iOS) && canImport(ActivityKit)
        try await LivingWorldCards.apply(snapshot)
        #endif
    }, reloadWidget: {
        #if canImport(WidgetKit) && os(iOS)
        WidgetCenter.shared.reloadTimelines(ofKind: "heron.living")
        #endif
    }, kept: .standard)
    fileprivate let timer: FocusClock
    fileprivate let now: () -> Date
    private let sink: (LivingWorldSnapshot) -> Void
    private let reloadWidget: () -> Void
    private let widgetStore: (() -> LivingWorldStore?)?
    private let activity: (@MainActor (LivingWorldSnapshot) async throws -> Void)?
    private(set) var widgetNeedsRetry = false
    private var activityNeedsRetry = false
    @ObservationIgnored private var pendingActivity: LivingWorldSnapshot?
    @ObservationIgnored private var sendingActivity = false

    var deliveryProblem: String? {
        switch (widgetNeedsRetry, activityNeedsRetry) {
        case (true, true): "The focus widget and Live Activity couldn't update. Reopen the app to retry."
        case (true, false): "The focus widget couldn't update. Reopen the app to retry."
        case (false, true): "The focus Live Activity couldn't start. Reopen the app to retry."
        case (false, false): nil
        }
    }
    private(set) var lastSnapshot = LivingWorldSnapshot.quiet
    @ObservationIgnored fileprivate var briefing = ""
    @ObservationIgnored fileprivate var waiting = 0
    /// Sends what was done here to the computer.
    @ObservationIgnored var onAct: () -> Void = {}
    @ObservationIgnored private var sending = false
    @ObservationIgnored private let kept: UserDefaults?
    private static let unsentKey = "focusUnsent"
    @ObservationIgnored var onChange: () -> Void = {}
    @ObservationIgnored var store: LivingWorldStore?

    init(now: @escaping () -> Date = { .now }, store: LivingWorldStore? = nil, automatic: Bool = false,
         widgetStore: (() -> LivingWorldStore?)? = nil,
         activity: (@MainActor (LivingWorldSnapshot) async throws -> Void)? = nil,
         reloadWidget: @escaping () -> Void = {}, kept: UserDefaults? = nil, sink: @escaping (LivingWorldSnapshot) -> Void = { _ in }) {
        self.now = now
        self.widgetStore = widgetStore
        self.activity = activity
        self.store = store ?? widgetStore?()
        self.reloadWidget = reloadWidget
        self.sink = sink
        self.kept = kept
        timer = FocusClock(now: now, automatic: automatic)
        if let kept = self.store?.read() {
            let phase = FocusPhase(rawValue: kept.phase) ?? .idle
            let defaults = FocusDuration.pomodoro
            let wire = FocusWire(phase: phase, remaining: kept.remaining,
                                 workSeconds: kept.workSeconds ?? defaults.workSeconds,
                                 breakSeconds: kept.breakSeconds ?? defaults.breakSeconds,
                                 pausedFrom: kept.pausedFrom.flatMap(FocusPhase.init(rawValue:)),
                                 deadline: kept.deadline ?? kept.at.addingTimeInterval(Double(kept.remaining)))
            timer.hear(wire)
            lastSnapshot = kept
            write(at: now())
        }
        timer.onChange = { [weak self] _, time in self?.write(at: time) }
        timer.restore(unsent: kept?.data(forKey: Self.unsentKey).flatMap { try? JSONDecoder().decode(SharedFocus.self, from: $0) })
        timer.onAct = { [weak self] _ in
            self?.keepUnsent()
            self?.onAct()
        }
    }

    fileprivate func keepUnsent() {
        kept?.set(timer.unsent.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.unsentKey)
    }

    /// Tells the computer what was done here. What it can't hear now is told when it can be reached again.
    func send(over link: any HeronLink, isCurrent: @escaping @MainActor () -> Bool) async {
        guard !sending else { return }
        sending = true
        defer { sending = false }
        while let mine = timer.unsent, isCurrent() {
            do {
                let now = try await link.share(mine)
                guard isCurrent() else { return }
                timer.sent(mine, now)
            } catch let error as LinkError where error == .tooOld {
                guard isCurrent() else { return }
                timer.sent(mine, nil)
            } catch { return }
            keepUnsent()
        }
    }

    func hear(_ shared: SharedFocus) { timer.hear(shared) }

    var session: FocusSession { timer.session }
    var wire: FocusWire { session.wire }

    func start(duration: FocusDuration = .pomodoro) { timer.start(duration: duration) }
    func pause() { timer.pause() }
    func resume() { timer.resume() }
    func reset() {
        timer.reset()
        write(at: now())
    }
    func takeBreak() { timer.takeBreak() }
    func hear(_ wire: FocusWire?) { timer.hear(wire) }
    func step() { timer.step() }
    func refresh() { timer.refresh() }

    func becameActive() {
        if widgetNeedsRetry { publish() } else { refresh() }
        if activityNeedsRetry, !sendingActivity { sendActivity(lastSnapshot) }
    }

    func publish(briefing: String? = nil, waiting: Int? = nil) {
        if let briefing { self.briefing = briefing.isEmpty ? "" : "Morning briefing" }
        if let waiting { self.waiting = waiting }
        let retry = widgetNeedsRetry && briefing == nil && waiting == nil
        let previous = lastSnapshot.checkpoint
        refresh()
        write(at: now())
        if retry, previous == lastSnapshot.checkpoint { saveWidget(lastSnapshot) }
    }

    private func saveWidget(_ snapshot: LivingWorldSnapshot) {
        if store == nil { store = widgetStore?() }
        guard store?.write(snapshot) ?? (widgetStore == nil) else {
            widgetNeedsRetry = true
            return
        }
        widgetNeedsRetry = false
        reloadWidget()
    }

    private func write(at time: Date) {
        let previous = lastSnapshot
        var snapshot = LivingWorldSnapshot(
            phase: session.phase.rawValue, remaining: session.remaining, clock: session.clock,
            mood: session.cue.mood, briefing: briefing, waiting: waiting, at: previous.at,
            workSeconds: session.duration.workSeconds, breakSeconds: session.duration.breakSeconds,
            pausedFrom: session.pausedFrom?.rawValue, deadline: session.deadline
        )
        guard snapshot != previous else { return }
        let checkpoint = snapshot.checkpoint != previous.checkpoint
        snapshot.at = time
        lastSnapshot = snapshot
        if checkpoint {
            saveWidget(snapshot)
            sink(snapshot)
            sendActivity(snapshot)
        }
        onChange()
    }

    private func sendActivity(_ snapshot: LivingWorldSnapshot) {
        guard let activity else { return }
        pendingActivity = snapshot
        guard !sendingActivity else { return }
        sendingActivity = true
        Task {
            while let latest = pendingActivity {
                pendingActivity = nil
                do {
                    try await activity(latest)
                    activityNeedsRetry = false
                } catch {
                    if pendingActivity == nil { activityNeedsRetry = true }
                }
            }
            sendingActivity = false
        }
    }
}

private extension LivingWorldSnapshot {
    var checkpoint: Self {
        guard deadline != nil else { return self }
        var copy = self
        copy.at = .distantPast
        copy.remaining = 0
        copy.clock = ""
        return copy
    }
}

#if os(iOS) && canImport(ActivityKit)
import ActivityKit

@MainActor
enum LivingWorldCards {
    static func apply(_ snapshot: LivingWorldSnapshot) async throws {
        let state = HeronLiveActivityState(snapshot)
        let content = ActivityContent(state: state, staleDate: state.endDate)
        if snapshot.phase == "idle" || snapshot.phase == "finished" {
            for activity in Activity<HeronLiveActivityAttributes>.activities {
                await activity.end(content, dismissalPolicy: .immediate)
            }
            return
        }
        if let current = Activity<HeronLiveActivityAttributes>.activities.first {
            await current.update(content)
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        _ = try Activity.request(attributes: HeronLiveActivityAttributes(), content: content)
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
        let model = Stage.shared.model
        let selected = model.visitSelection
        let words: String
        if await model.wakes(within: 5), selected == model.visitSelection, let briefing = await model.freshBriefing() {
            model.focus?.publish(briefing: "Morning briefing", waiting: model.focusWaiting)
            words = briefing
        } else {
            words = "I couldn’t load your briefing. Check your connection to the computer and try again."
        }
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
        let model = Stage.shared.model
        let selected = model.visitSelection
        let words: String
        if await model.wakes(within: 5), selected == model.visitSelection, await model.loadNeeds(), model.status == .awake {
            let waiting = model.focusWaiting
            words = waiting == 0 ? "Nothing needs your answer." : waiting == 1 ? "One thing needs your answer." : "\(waiting) things need your answer."
        } else {
            words = "I couldn’t check your inbox. Check your connection to the computer and try again."
        }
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
        Stage.shared.wantsChat = true
        return .result()
    }
}
#endif

enum PhoneSpeech {
    #if os(iOS)
    private static let speaker = AVSpeechSynthesizer()
    #endif

    static func stop() {
        #if os(iOS)
        speaker.stopSpeaking(at: .immediate)
        #endif
    }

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
        compose(today: model.today, waiting: model.needs.count)
    }

    static func compose(today: Today, waiting: Int) -> String {
        MorningBriefing.compose(events: today.events.map(\.title), tasks: today.dueTasks.map(\.title),
                                mail: today.newMail, mailPending: today.mailProgress?.isEmpty == false, waiting: waiting).spoken
    }
}
