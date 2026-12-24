#if os(iOS)
import HeronAvatar
import HeronPush
import LocalAuthentication
import SwiftUI

/// The whole app: pairing until there is a computer, then the lake.
public struct RootView: View {
    @State private var model: PhoneModel
    @State private var call: PhoneCall
    private let notifier: Notifier
    @State private var page: LakeHome.Page?
    @State private var showsNeeds = false
    /// A pairing link opened from outside the app. It is used only after the owner says yes.
    @State private var offered: PairLink?
    @State private var offersFace = false
    @Environment(\.scenePhase) private var phase

    public init(model: PhoneModel, notifier: Notifier) {
        _model = State(initialValue: model)
        _call = State(initialValue: PhoneCall(model))
        self.notifier = notifier
    }

    public var body: some View {
        Group {
            if model.chosen == nil { PairView(model: model) } else { LakeHome(model: model, call: call, page: $page, showsNeeds: $showsNeeds).modifier(Around(model: model)) }
        }
        .overlay { if let ringing = model.ringing, showsRinging { RingingView(model: model, ringing: ringing) { pickUp(await model.answerRing()) } } }
        .tint(Look.accent)
        .onChange(of: phase, initial: true) { _, now in
            if now == .active { model.resume() } else if now == .background {
                // Nobody should be listened to who isn't looking.
                call.end("Your call ended when you left \(AppName.text).")
                model.pause()
            }
            notifier.onScreen = now == .active ? model.chosen : nil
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
                } else if target.kind == .call || target.kind == .missed {
                    pickUp(await model.answer(target))
                } else if target.session != nil { page = .conversation }
            }
        }
        .onChange(of: isClear, initial: true) { _, clear in notifier.ringsInApp = clear }
        .onChange(of: notifier.rang) { _, target in
            guard target != nil else { return }
            notifier.rang = nil
            Task { await model.loadRinging() }
        }
        .onChange(of: model.chosen) {
            call.end(nil)
            guard phase == .active else { return }
            model.resume()
            notifier.onScreen = model.chosen
        }
        .onChange(of: "\(model.status == .awake) \(model.asksAI) \(page == nil)") { offerFace() }
        .onOpenURL { url in
            page = nil
            offered = PairLink(url.absoluteString)
        }
        .modifier(PairQuestion(model: model, offered: $offered))
        .sheet(isPresented: $offersFace) { ApproveSetup(model: model) }
    }

    /// Nothing covers the lake.
    private var isClear: Bool { page == nil && !showsNeeds && !offersFace && offered == nil }

    /// Under a sheet the ringing could not be seen, so the notification does it there. Without notifications it waits behind.
    private var showsRinging: Bool { !call.isOn && !call.isConnecting && !model.asksAI && (isClear || notifier.token == nil) }

    /// The owner took a call: whoever called speaks first.
    private func pickUp(_ opening: Opening?) {
        guard let opening else { return }
        (page, showsNeeds, offersFace) = (nil, false, false)
        Task { await call.start(opening.agent, opening: opening.text) }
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
