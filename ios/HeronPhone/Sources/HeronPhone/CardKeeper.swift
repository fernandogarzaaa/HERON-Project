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
        if let work, work.attributes.computer != model.chosen { drop(model) }
        guard showsWork else { return drop(model) }
        guard let card = model.workCard(names: names) else { return }
        if card.over {
            isUnwanted = false
            return finishSoon(card, model)
        }
        ending?.cancel()
        ending = nil
        if let work {
            if work.attributes.card(work.content.state) != card || work.activityState == .stale { Task { await work.update(content(card)) } }
        } else if isOpen, card.working > 0, !isUnwanted, let computer = model.chosen, ActivityAuthorizationInfo().areActivitiesEnabled,
                  let new = try? Activity.request(attributes: WorkActivity(computer: computer), content: content(card), pushType: .token) {
            adopt(new)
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
    private func content(_ card: WorkCard) -> ActivityContent<WorkActivity.ContentState> {
        ActivityContent(state: .init(card), staleDate: .now.addingTimeInterval(isFollowed ? 3600 : 600), relevanceScore: card.waiting > 0 ? 100 : 50)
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
                    (self.work, self.token) = (nil, nil)
                    return
                }
            },
        ]
    }

    /// Apple gave the card its address.
    var onToken: () -> Void = {}

    /// Give the computer the card's address.
    func tell(_ model: PhoneModel) {
        guard let work, let token, !isFollowed, !isTelling else { return }
        isTelling = true
        // The owner often locks the phone right after giving a job. iOS lets this be finished first.
        let time = UIApplication.running?.beginBackgroundTask() ?? .invalid
        Task {
            let done = await model.followCard(token: token, key: work.attributes.key, names: names)
            isTelling = false
            if self.work?.id == work.id, self.token == token {
                isFollowed = done
                if done, let card = work.attributes.card(work.content.state) { await work.update(content(card)) }
            }
            UIApplication.running?.endBackgroundTask(time)
            // Apple gave the card another address meanwhile.
            if self.token != token { tell(model) }
        }
    }

    /// One agent often takes over from another, so it waits a little.
    private func finishSoon(_ card: WorkCard, _ model: PhoneModel) {
        guard let work, ending == nil else { return }
        ending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled, let self, self.work?.id == work.id else { return }
            self.ending = nil
            await work.end(ActivityContent(state: .init(card), staleDate: nil), dismissalPolicy: .after(.now.addingTimeInterval(600)))
            self.forget(model)
        }
    }

    /// Take the card away now.
    private func drop(_ model: PhoneModel) {
        guard let work else { return }
        Self.finish(work)
        forget(model)
    }

    private func forget(_ model: PhoneModel) {
        ending?.cancel()
        let wasFollowed = isFollowed
        (work, token, ending, isFollowed) = (nil, nil, nil, false)
        for watch in watches { watch.cancel() }
        if wasFollowed { Task { await model.unfollowCard() } }
    }

    private static func finish<A: ActivityAttributes>(_ card: Activity<A>) { Task { await card.end(nil, dismissalPolicy: .immediate) } }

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
