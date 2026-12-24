#if os(iOS)
import HeronPush
import LocalAuthentication
import SwiftUI

/// The whole app: pairing until there is a computer, then three tabs.
public struct RootView: View {
    enum Tab { case heron, needs, working }

    @State private var model: PhoneModel
    private let notifier: Notifier
    @State private var tab = Tab.heron
    /// A pairing link opened from outside the app. It is used only after the owner says yes.
    @State private var offered: PairLink?
    @State private var showsComputers = false
    @Environment(\.scenePhase) private var phase

    public init(model: PhoneModel, notifier: Notifier) {
        _model = State(initialValue: model)
        self.notifier = notifier
    }

    public var body: some View {
        Group {
            if model.chosen == nil { PairView(model: model) } else { tabs }
        }
        .tint(Look.accent)
        .onChange(of: phase, initial: true) { _, now in
            if now == .active { model.resume() } else if now == .background { model.pause() }
            notifier.onScreen = now == .active ? model.chosen : nil
        }
        // Asked once there is a computer that has something to say.
        .task(id: model.pushRelay) { if model.pushRelay != nil { await notifier.turnOn() } }
        .onChange(of: notifier.token, initial: true) { _, token in model.pushToken = token }
        .onChange(of: notifier.tapped, initial: true) { _, target in
            guard let target else { return }
            notifier.tapped = nil
            tab = target.kind == .needs ? .needs : .heron
            Task { _ = await model.open(target) }
        }
        .onChange(of: model.chosen) {
            guard phase == .active else { return }
            model.resume()
            notifier.onScreen = model.chosen
        }
        .onOpenURL { offered = PairLink($0.absoluteString) }
        .confirmationDialog("Pair with a computer?", isPresented: Binding { offered != nil } set: { if !$0 { offered = nil } }, titleVisibility: .visible, presenting: offered) { link in
            Button("Pair") {
                Task { do { try await model.pair(link, phoneName: UIDevice.current.name) } catch { model.problem = PhoneModel.describe(error) } }
            }
        } message: { link in
            Text("Only go on if you just showed this code on your own computer. It is at \(link.hosts[0]).")
        }
        .alert("Heron", isPresented: Binding { model.problem != nil } set: { if !$0 { model.problem = nil } }, presenting: model.problem) { _ in
            Button("OK") {}
        } message: { Text($0) }
        .sheet(isPresented: $showsComputers) { ComputersView(model: model) }
    }

    private var tabs: some View {
        TabView(selection: $tab) {
            HomeView(model: model, showsComputers: $showsComputers) { tab = .needs }
                .tabItem { Label("Heron", systemImage: "bubble.left") }.tag(Tab.heron)
            NeedsView(model: model)
                .tabItem { Label("Needs you", systemImage: "exclamationmark.circle") }.badge(model.needs.count).tag(Tab.needs)
            WorkingView(model: model) { tab = .heron }
                .tabItem { Label("Working", systemImage: "person.2") }.tag(Tab.working)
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

    /// What the phone uses for it, for the button's words. Nil when the phone has no passcode at all.
    static let way: String? = {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { return nil }
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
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

    private var words: (String, String) {
        switch model.status {
        case .connecting: ("Connecting", "ellipsis")
        case .awake: (model.computerName, "laptopcomputer")
        case .away: ("Not reachable", "wifi.slash")
        case .notPaired: ("Not paired", "xmark.circle")
        }
    }

    var body: some View {
        Label(words.0, systemImage: words.1)
            .font(.subheadline.weight(.medium)).lineLimit(1)
            .padding(.horizontal, 12).padding(.vertical, 8)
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
