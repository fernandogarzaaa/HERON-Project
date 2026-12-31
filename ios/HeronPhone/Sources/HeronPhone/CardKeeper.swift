import Foundation
import HeronGlance

extension PhoneModel {
    /// What the card on the Lock Screen may say now. Nil for the demo, and until the computer said how things are.
    func workCard(names: Bool) -> WorkCard? {
        guard let glance else { return nil }
        let one = glance.agents.first { $0.state == (glance.waiting > 0 ? .waiting : .working) }
        guard names, let one else { return WorkCard(working: glance.working, waiting: glance.waiting) }
        return WorkCard(working: glance.working, waiting: glance.waiting, who: one.name, title: title(of: workers.first { $0.id == one.id }?.sessionId))
    }
}

/// The owner's choices about the Lock Screen.
enum CardChoice {
    /// Show a card while agents work. On until the owner turns it off.
    static let work = "card-work"
    /// Let it name agents and conversations. Off until the owner turns it on.
    static let names = "card-names"
}

#if os(iOS)
import ActivityKit
import UIKit

/// Keeps the cards on the Lock Screen and in the Dynamic Island: one while agents work, one while a call goes on.
@MainActor
final class CardKeeper {
    /// The owner took the card of a call away.
    var onCallHidden: () -> Void = {}

    private var work: Activity<WorkActivity>?
    private var call: Activity<CallActivity>?
    private var token: String?
    /// The computer has the card's address and keeps it up to date.
    private var isFollowed = false
    /// Where the computer was told to follow the card. The app may talk to another one by the time the card goes.
    private var follower: (any HeronLink)?
    /// The computer is being told to stop. It keeps one card for this phone, so the next one waits for that.
    private var leaving: Task<Void, Never>?
    private var isTelling = false
    /// The owner swiped the card away. The next one comes with new work.
    private var isUnwanted = false
    private var ending: Task<Void, Never>?
    private var watches: [Task<Void, Never>] = []

    private var showsWork: Bool { UserDefaults.standard.object(forKey: CardChoice.work) as? Bool ?? true }
    private var names: Bool { UserDefaults.standard.bool(forKey: CardChoice.names) }

    init() {
        // The app may have ended while a card was up. The call it showed is over; the work may not be.
        for old in Activity<CallActivity>.activities { Self.finish(old) }
        for old in Activity<WorkActivity>.activities where old.activityState != .ended && old.activityState != .dismissed {
            if work == nil { adopt(old) } else { Self.finish(old) }
        }
    }

    // MARK: Work

    /// What the app knows has changed. `isOpen`: iOS starts a card only while the app is on screen.
    func keep(_ model: PhoneModel, isOpen: Bool) {
        if let work, work.attributes.computer != model.chosen { drop() }
        guard showsWork else { return drop() }
        guard let card = model.workCard(names: names) else { return }
        if card.over {
            isUnwanted = false
            return finishSoon(card)
        }
        ending?.cancel()
        ending = nil
        if let work {
            if work.attributes.card(work.content.state) != card || work.activityState == .stale { Task { await work.update(content(card, for: work.attributes)) } }
        } else if isOpen, card.working > 0, !isUnwanted, let computer = model.chosen, ActivityAuthorizationInfo().areActivitiesEnabled {
            let about = WorkActivity(computer: computer)
            if let new = try? Activity.request(attributes: about, content: content(card, for: about), pushType: .token) { adopt(new) }
        }
        tell(model)
    }

    /// Say the address again: the computer may have been started anew.
    func opened(_ model: PhoneModel) {
        isFollowed = false
        keep(model, isOpen: true)
    }

    /// Names were allowed or not, or the card itself.
    func chose(_ model: PhoneModel) { opened(model) }

    /// Until the computer keeps the card up to date, it is old after a few minutes.
    private func content(_ card: WorkCard, for about: WorkActivity) -> ActivityContent<WorkActivity.ContentState> {
        ActivityContent(state: about.state(card), staleDate: .now.addingTimeInterval(isFollowed ? 3600 : 600), relevanceScore: card.waiting > 0 ? 100 : 50)
    }

    private func adopt(_ card: Activity<WorkActivity>) {
        for watch in watches { watch.cancel() }
        (work, isFollowed, token) = (card, false, card.pushToken?.hex)
        watches = [
            Task { [weak self] in
                for await token in card.pushTokenUpdates {
                    guard let self, self.work?.id == card.id else { return }
                    if self.token != token.hex { (self.token, self.isFollowed) = (token.hex, false) }
                    self.onToken()
                }
            },
            Task { [weak self] in
                for await state in card.activityStateUpdates where state == .ended || state == .dismissed {
                    guard let self, self.work?.id == card.id else { return }
                    // Taken away while it still said something: the owner doesn't want it.
                    if state == .dismissed, card.attributes.card(card.content.state)?.over != true { self.isUnwanted = true }
                    // One that the computer ended is off its list already.
                    if state == .ended { self.follower = nil }
                    return self.forget()
                }
            },
        ]
    }

    /// Apple gave the card its address.
    var onToken: () -> Void = {}

    struct Registration: Equatable {
        let activity: String?
        let token: String?
        let computer: String?
        /// Whether the computer may put names on it.
        var names = false
    }

    static func register(_ request: Registration, after leave: @MainActor () async -> Void,
                         current: () -> Registration, send: @MainActor () async -> (any HeronLink)?) async -> (any HeronLink)? {
        await leave()
        guard current() == request else { return nil }
        return await send()
    }

    /// Says it until what was said is still so. `current` is nil when there is no card to follow. A card that is gone is taken
    /// off again before the next one is said, because the computer keeps one for this phone.
    static func follow(current: @MainActor () -> Registration?, after leave: @MainActor () async -> Void,
                       send: @MainActor (Registration) async -> (any HeronLink)?, retire: @MainActor (any HeronLink) async -> Void) async -> (follower: (any HeronLink)?, isLatest: Bool) {
        var follower: (any HeronLink)?
        while let request = current() {
            let link = await register(request, after: leave, current: { current() ?? Registration(activity: nil, token: nil, computer: nil) }, send: { await send(request) })
            if let link { follower = link }
            let now = current()
            if now == request { return (follower, link != nil) }
            if let old = follower, now?.activity != request.activity || now?.computer != request.computer {
                follower = nil
                await retire(old)
            }
        }
        return (nil, false)
    }

    static func endWork(_ id: String, current: () -> String?, end: @MainActor () async -> Void, forget: () -> Void) async {
        await end()
        guard current() == id else { return }
        forget()
    }

    /// Give the computer the card's address.
    func tell(_ model: PhoneModel) {
        guard work != nil, token != nil, !isFollowed, !isTelling, work?.attributes.computer == model.chosen else { return }
        isTelling = true
        // The owner often locks the phone right after giving a job. iOS lets this be finished first.
        let time = UIApplication.running?.beginBackgroundTask() ?? .invalid
        Task {
            let told = await Self.follow(current: {
                guard let work = self.work, let token = self.token, work.attributes.computer == model.chosen else { return nil }
                return Registration(activity: work.id, token: token, computer: work.attributes.computer, names: self.names)
            }, after: { await self.leaving?.value }, send: { request in
                guard let work = self.work, work.id == request.activity, let token = request.token else { return nil }
                return await model.followCard(token: token, key: work.attributes.key, names: request.names)
            }, retire: { link in try? await link.follow(card: nil) })
            if let link = told.follower { follower = link }
            if told.isLatest, let work {
                isFollowed = true
                if let card = work.attributes.card(work.content.state) { await work.update(content(card, for: work.attributes)) }
            }
            isTelling = false
            UIApplication.running?.endBackgroundTask(time)
        }
    }

    /// One agent often takes over from another, so it waits a little.
    private func finishSoon(_ card: WorkCard) {
        guard let work, ending == nil else { return }
        ending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled, let self, self.work?.id == work.id else { return }
            self.ending = nil
            await Self.endWork(work.id, current: { self.work?.id }, end: {
                await work.end(ActivityContent(state: work.attributes.state(card), staleDate: nil), dismissalPolicy: .after(.now.addingTimeInterval(600)))
            }, forget: { self.forget() })
        }
    }

    /// Take the card away now.
    private func drop() {
        guard let work else { return }
        Self.finish(work)
        forget()
    }

    private func forget() {
        ending?.cancel()
        let link = follower
        (work, token, ending, isFollowed, follower) = (nil, nil, nil, false, nil)
        for watch in watches { watch.cancel() }
        if let link { leaving = Task { try? await link.follow(card: nil) } }
    }

    private static func finish<A: ActivityAttributes & Sendable>(_ card: Activity<A>) { Task { await card.end(nil, dismissalPolicy: .immediate) } }

    // MARK: A call

    /// Whether the card of the call can be seen. Without it nobody could tell that the microphone is open.
    var showsCall: Bool { call.map { $0.activityState == .active || $0.activityState == .stale } ?? false }

    func keep(_ now: PhoneCall, needsYou: Bool, isOpen: Bool) {
        guard now.isOn else {
            if let call { Self.finish(call) }
            call = nil
            return
        }
        let content = ActivityContent(state: CallActivity.ContentState(name: names ? now.name : nil, isMuted: now.isMuted, needsYou: needsYou), staleDate: nil, relevanceScore: 200)
        if let call {
            if call.content.state != content.state { Task { await call.update(content) } }
        } else if isOpen, ActivityAuthorizationInfo().areActivitiesEnabled, let new = try? Activity.request(attributes: CallActivity(startedAt: now.startedAt), content: content) {
            call = new
            Task { [weak self] in
                for await state in new.activityStateUpdates where state == .ended || state == .dismissed {
                    guard let self, self.call?.id == new.id else { return }
                    self.call = nil
                    self.onCallHidden()
                    return
                }
            }
        }
    }
}

private extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}
#endif
