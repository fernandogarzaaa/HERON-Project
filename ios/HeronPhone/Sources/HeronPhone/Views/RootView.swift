#if os(iOS)
import HeronAvatar
import HeronGlance
import HeronPush
import LocalAuthentication
import SwiftUI

/// The whole app: pairing until there is a computer, then the lake.
public struct RootView: View {
    @State private var model: PhoneModel
    @State private var call: PhoneCall
    private let notifier: Notifier
    private let keeper: GlanceKeeper
    @State private var page: LakeHome.Page?
    @State private var showsNeeds = false
    /// A pairing link opened from outside the app. It is used only after the owner says yes.
    @State private var offered: PairLink?
    @State private var offersFace = false
    @Environment(\.scenePhase) private var phase

    public init(model: PhoneModel, notifier: Notifier, keeper: GlanceKeeper) {
        _model = State(initialValue: model)
        _call = State(initialValue: PhoneCall(model))
        (self.notifier, self.keeper) = (notifier, keeper)
    }

    public var body: some View {
        Group {
            if model.chosen == nil { PairView(model: model) } else { LakeHome(model: model, call: call, page: $page, showsNeeds: $showsNeeds).modifier(Around(model: model)) }
        }
        .tint(Look.accent)
        .onChange(of: phase, initial: true) { _, now in
            if now == .active { model.resume() } else if now == .background {
                // Nobody should be listened to who isn't looking.
                call.end("Your call ended when you left \(AppName.text).")
                model.pause()
                keeper.plan(model)
            }
            notifier.onScreen = now == .active ? model.chosen : nil
            if now == .active { showAsked() }
        }
        // Nobody touches the screen on a call, and a phone that locks itself would end it.
        .onChange(of: call.isOn) { _, on in UIApplication.shared.isIdleTimerDisabled = on }
        // Asked once there is a computer that has something to say.
        .task(id: model.pushRelay) { if model.pushRelay != nil { await notifier.turnOn() } }
        .onChange(of: notifier.token, initial: true) { _, token in model.pushToken = token }
        .onChange(of: notifier.tapped, initial: true) { _, target in
            guard let target else { return }
            notifier.tapped = nil
            Task {
                guard await model.open(target) else { return }
                if target.kind == .needs {
                    await model.refresh()
                    showsNeeds = true
                } else if target.session != nil { page = .conversation }
            }
        }
        .onChange(of: model.chosen) {
            call.end(nil)
            guard phase == .active else { return }
            model.resume()
            notifier.onScreen = model.chosen
        }
        .onChange(of: "\(model.status == .awake) \(model.asksAI) \(page == nil)") { offerFace() }
        // The computers first, so nothing is kept about one that is gone.
        .onChange(of: Paired(model), initial: true) { _, now in keeper.follow(chosen: now.chosen, paired: now.ids) }
        .onChange(of: model.glance) { keeper.keep(model) }
        .onChange(of: keeper.asked) { showAsked() }
        .onOpenURL { url in
            page = nil
            // A widget. Every other link is for pairing, which asks first.
            if GlanceLink.isNeeds(url) { return showNeeds() }
            offered = PairLink(url.absoluteString)
        }
        .modifier(PairQuestion(model: model, offered: $offered))
        .sheet(isPresented: $offersFace) { ApproveSetup(model: model) }
    }

    private struct Paired: Equatable {
        let chosen: String?, ids: [String]
        @MainActor init(_ model: PhoneModel) { (chosen, ids) = (model.chosen, model.computers.map(\.id)) }
    }

    private func showNeeds(first need: String? = nil) {
        guard model.chosen != nil else { return }
        model.askedFor = need
        Task {
            await model.refresh()
            page = nil
            showsNeeds = true
        }
    }

    /// What the owner chose to answer here, on the Watch.
    private func showAsked() {
        if phase == .active, let need = keeper.takeAsked() { showNeeds(first: need) }
    }

    /// Once for each computer, when nothing else is on screen.
    private func offerFace() {
        guard model.status == .awake, !model.asksAI, page == nil, model.canSign, model.approving == .off, let id = model.chosen else { return }
        let asked = "face-offered-\(id)"
        guard !UserDefaults.standard.bool(forKey: asked) else { return }
        UserDefaults.standard.set(true, forKey: asked)
        offersFace = true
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
            Text(words.0).lineLimit(1)
        }
        .font(.subheadline.weight(.semibold))
        .padding(.horizontal, 14).frame(minHeight: 44).frame(maxWidth: 210)
        .fixedSize(horizontal: true, vertical: false)
        .foregroundStyle(Look.ink)
        .background(Look.window.opacity(0.92), in: .capsule)
    }
}

/// Why the computer doesn't answer, and what to do about it.
struct AwayNote: View {
    let model: PhoneModel

    var body: some View {
        switch model.status {
        case .away(let why): note(why) { Button("Try again") { model.retry() } }
        case .notPaired(let why): note(why) { Button("Forget this computer", role: .destructive) { if let id = model.chosen { model.forget(id) } } }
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
