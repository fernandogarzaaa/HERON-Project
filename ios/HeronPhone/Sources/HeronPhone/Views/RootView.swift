#if os(iOS)
import HeronAvatar
import HeronGlance
import HeronPractice
import HeronPush
import LocalAuthentication
import SwiftUI

/// The whole app: pairing until there is a computer, then the lake.
public struct RootView: View {
    private let stage: Stage
    private let notifier: Notifier
    private let keeper: GlanceKeeper
    @State private var page: LakeHome.Page?
    @State private var showsNeeds = false
    /// A pairing link opened from outside the app. It is used only after the owner says yes.
    @State private var offered: PairLink?
    @State private var offersFace = false
    @Environment(\.scenePhase) private var phase

    public init(stage: Stage, notifier: Notifier, keeper: GlanceKeeper) { (self.stage, self.notifier, self.keeper) = (stage, notifier, keeper) }

    static func keepsScreenAwake(call: PhoneCall, practice: PracticeStore?) -> Bool {
        !call.isInCar && (call.isOn || practice?.isVoice == true)
    }

    private var model: PhoneModel { stage.model }
    private var call: PhoneCall { stage.call }

    public var body: some View {
        Group {
            if model.chosen == nil {
                if let why = model.unread { UnreadView(model: model, why: why) } else { PairView(model: model) }
            } else {
                LakeHome(model: model, call: call, cards: stage.cards, page: $page,
                         showsNeeds: $showsNeeds, idleAllowed: isClear && canOpenQuickAsk)
                    .modifier(Around(model: model))
            }
        }
        .modifier(Rings(model: model, notifier: notifier, isClear: isClear, shows: showsRinging, pickUp: pickUp))
        .tint(Look.accent)
        .onChange(of: phase, initial: true) { _, now in
            if now == .active { stage.show(.phone) } else if now == .background {
                stage.hide(.phone)
                keeper.plan(model)
            }
            notifier.onScreen = now == .active ? model.chosen : nil
            if now == .active {
                Task { await notifier.look() }
                showAsked()
                openPracticeIfRequested()
            }
        }
        .onChange(of: Self.keepsScreenAwake(call: call, practice: model.practice), initial: true) { _, awake in
            UIApplication.running?.isIdleTimerDisabled = awake
        }
        // Asked once there is a computer that has something to say.
        .task(id: model.pushRelay) { if model.pushRelay != nil { await notifier.turnOn() } }
        .onChange(of: notifier.token, initial: true) { _, token in model.pushToken = token }
        .onChange(of: notifier.allowed, initial: true) { _, allowed in model.mayNotify = allowed }
        .onChange(of: notifier.unregistered, initial: true) { _, failed in model.appleRefused = failed }
        .onChange(of: notifier.tapped, initial: true) { _, target in
            guard let target else { return }
            notifier.tapped = nil
            guard !model.isPracticing else { return model.problem = "End practice first, then open the notification again." }
            Task {
                guard !model.isPracticing, await model.open(target), !model.isPracticing else { return }
                if target.kind == .needs {
                    showNeeds(tapped: target.need)
                } else if target.kind == .call || target.kind == .missed {
                    await pickUp(await model.answer(target))
                } else if target.session != nil { page = .conversation }
            }
        }
        // Asked for from outside the app. iOS has unlocked the phone by then.
        .onChange(of: stage.wanted, initial: true) { _, agent in
            guard let agent else { return }
            stage.wanted = nil
            guard !model.isPracticing else { return model.problem = "End practice first, then start a call." }
            // Without a computer the pairing screen is up, which is what is needed first.
            guard model.chosen != nil else { return }
            (page, showsNeeds, offersFace) = (nil, false, false)
            stage.show(.phone)
            stage.ring(agent)
        }
        .onChange(of: stage.wantedPractice, initial: true) { _, _ in openPracticeIfRequested() }
        .onChange(of: stage.wantsChat, initial: true) { _, requested in
            if requested { openQuickAsk() }
        }
        .onChange(of: model.chosen) {
            stage.switched()
            if phase == .active { notifier.onScreen = model.chosen }
        }
        .onChange(of: "\(model.status == .awake) \(model.asksAI) \(page == nil)") { offerFace() }
        // The computers first, so nothing is kept about one that is gone.
        .onChange(of: Paired(model), initial: true) { _, now in keeper.follow(chosen: now.chosen, paired: now.ids) }
        .onChange(of: model.glance) { keeper.keep(model) }
        .onChange(of: keeper.asked) { showAsked() }
        .onOpenURL { url in
            guard !model.isPracticing else { return model.problem = "End practice first, then open this link again." }
            page = nil
            // A widget. Every other link is for pairing, which asks first.
            if GlanceLink.isNeeds(url) { return showNeeds() }
            offered = PairLink(url.absoluteString)
        }
        .modifier(PairQuestion(model: model, offered: $offered))
        .sheet(isPresented: $offersFace) { ApproveSetup(model: model) }
        // Last, so the sheets have it too.
        .comfortableText()
    }

    private func showNeeds(first request: GlanceWire.Question) {
        Task {
            guard await model.selectWatchQuestion(request) else { return }
            page = nil
            showsNeeds = true
        }
    }

    private func openPracticeIfRequested() {
        guard phase == .active, stage.wantedPractice != nil else { return }
        let clear = (page == nil || page == .practice) && !showsNeeds && !offersFace && offered == nil
        if stage.takePracticeShortcut(canPresent: clear) { page = .practice }
    }

    private var canOpenQuickAsk: Bool {
        !model.usesVoices && !call.isOn && !call.isConnecting && !stage.isRinging
    }

    private func openQuickAsk() {
        stage.wantsChat = false
        guard model.chosen != nil else { return }
        guard canOpenQuickAsk else {
            model.problem = "End the call or voice preview before starting a chat."
            return
        }
        let selected = model.visitSelection
        Task {
            guard selected == model.visitSelection, canOpenQuickAsk else { return }
            let result = await PhoneOffice.run(.quickAsk, model: model, focus: .shared)
            guard selected == model.visitSelection, canOpenQuickAsk else { return }
            switch result {
            case .conversation: (page, showsNeeds, offersFace) = (.conversation, false, false)
            case .note(let reason): model.problem = reason
            default: break
            }
        }
    }

    /// Nothing covers the lake, and nobody listens to voices or records one.
    private var isClear: Bool { !model.usesVoices && page == nil && !showsNeeds && !offersFace && offered == nil }

    /// Under a sheet the ringing could not be seen, so the notification does it there. Without notifications it waits behind.
    private var showsRinging: Bool { model.canPickUp && !model.asksAI && (isClear || notifier.token == nil) }

    /// The owner took a call: whoever called speaks first.
    private func pickUp(_ opening: Opening?) async {
        guard let opening, model.chosen != nil, model.canPickUp, !Task.isCancelled else { return }
        (page, showsNeeds, offersFace) = (nil, false, false)
        // A tapped notification can be faster than the screen, and a call that nobody sees is ended.
        stage.show(.phone)
        await call.start(opening.agent, opening: opening.text)
    }

    private struct Paired: Equatable {
        let chosen: String?, ids: [String]
        @MainActor init(_ model: PhoneModel) { (chosen, ids) = (model.chosen, model.computers.map(\.id)) }
    }

    /// `tapped` comes from a notification. That question may be over or put aside by now, and then the others show.
    private func showNeeds(first need: String? = nil, tapped: String? = nil) {
        guard model.chosen != nil else { return }
        let selected = model.notificationSession
        Task {
            guard selected == model.notificationSession, !Task.isCancelled else { return }
            await model.refresh()
            guard selected == model.notificationSession, !model.usesVoices, !Task.isCancelled else { return }
            if let need, !model.needs.contains(where: { $0.id == need }) {
                model.problem = "That question is no longer in this computer’s list."
                return
            }
            model.askedFor = need ?? tapped.flatMap { id in model.needs.contains { $0.id == id } ? id : nil }
            page = nil
            showsNeeds = true
        }
    }

    /// What the owner chose to answer here, on the Watch.
    private func showAsked() {
        if phase == .active, !model.isPracticing, let need = keeper.takeAsked() { showNeeds(first: need) }
    }

    /// Once for each computer, when nothing else is on screen.
    private func offerFace() {
        guard model.status == .awake, !model.asksAI, page == nil, !call.isOn, !call.isConnecting, !stage.isRinging, model.canSign, model.approving == .off, let id = model.chosen else { return }
        let asked = "face-offered-\(id)"
        guard !UserDefaults.standard.bool(forKey: asked) else { return }
        UserDefaults.standard.set(true, forKey: asked)
        offersFace = true
    }
}

/// An agent that calls, over whatever is on screen.
private struct Rings: ViewModifier {
    let model: PhoneModel
    let notifier: Notifier
    let isClear: Bool
    let shows: Bool
    let pickUp: @MainActor (Opening?) async -> Void

    func body(content: Content) -> some View {
        content
            .overlay { if let ringing = model.ringing, shows { RingingView(model: model, ringing: ringing) { await pickUp(await model.answerRing(ringing.id)) } } }
            .onChange(of: isClear, initial: true) { _, clear in notifier.ringsInApp = clear }
            .onChange(of: notifier.rang) { _, target in
                guard target != nil else { return }
                notifier.rang = nil
                Task { await model.loadRinging() }
            }
    }
}

/// Asks for the owner's face, finger or passcode.
enum Owner {
    static func confirm(_ why: String) async -> Bool {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { return false }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: why)) ?? false
    }

    /// What a signed yes uses, which is never the passcode.
    static var face: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        return context.biometryType == .touchID ? "Touch ID" : "Face ID"
    }

    /// What the phone uses for it, for the button's words. Nil when the phone has no passcode at all.
    static let way: String? = {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { return nil }
        // Not set up means that the phone asks for its passcode.
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { return "your passcode" }
        return switch context.biometryType {
        case .faceID: "Face ID"
        case .touchID: "Touch ID"
        default: "your passcode"
        }
    }()
}

/// Whether the computer answers, in a word.
struct StatusPill: View {
    let model: PhoneModel
    /// The widest the pill gets when the row has room. It still shrinks first when the row is full.
    static let widest: CGFloat = 200
    /// The dot, the gap after it and the padding on both sides.
    static let around: CGFloat = 9 + 7 + 20

    private var words: (String, Color) {
        switch model.status {
        case .connecting: ("Connecting", Look.ink2)
        case .awake: (model.computerName, Look.ok)
        case .away: ("Not reachable", Look.danger)
        case .notPaired: ("Not paired", Look.danger)
        }
    }

    var body: some View {
        HStack(spacing: 7) {
            Circle().fill(words.1).frame(width: 9, height: 9)
            Text(words.0).lineLimit(1).truncationMode(.tail)
        }
        .font(.subheadline.weight(.semibold))
        .padding(.horizontal, 10).frame(minHeight: 36).frame(maxWidth: Self.widest)
        .foregroundStyle(Look.ink)
        .background(Look.window.opacity(0.92), in: .capsule)
    }
}

extension View {
    /// Asks before a computer is forgotten.
    func forgetting(_ computer: Binding<Computer?>, _ model: PhoneModel) -> some View {
        confirmationDialog("Forget this computer?", isPresented: Binding { computer.wrappedValue != nil } set: { if !$0 { computer.wrappedValue = nil } }, titleVisibility: .visible, presenting: computer.wrappedValue) { one in
            Button("Forget \(model.label(one))", role: .destructive) { model.forget(one.id) }
        } message: { _ in Text("This phone's jobs at places for it, and anything you shared that wasn't sent yet, are removed too. Your conversations stay on the computer. To use it from here again, pair it again.") }
    }
}

/// Why the computer doesn't answer, and what to do about it.
struct AwayNote: View {
    let model: PhoneModel
    @State private var forgets: Computer?

    var body: some View {
        switch model.status {
        case .away(let why): note(why) { Button("Try again") { model.retry() } }
        case .notPaired(let why): note(why) { Button("Forget this computer", role: .destructive) { forgets = model.computers.first { $0.id == model.chosen } }.forgetting($forgets, model) }
        case .connecting, .awake: EmptyView()
        }
    }

    private func note(_ why: String, @ViewBuilder action: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(why).foregroundStyle(Look.ink)
            action().fontWeight(.semibold)
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Look.raised, in: .rect(cornerRadius: 16))
    }
}
#endif
