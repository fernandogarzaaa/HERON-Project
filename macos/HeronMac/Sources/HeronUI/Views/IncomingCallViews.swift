import HeronAvatar
import HeronCore
import SwiftUI

/// A call from Heron, over the other windows: who calls, why, and what to do about it.
public struct IncomingCallView: View {
    @Bindable var model: AppModel
    let ringing: IncomingCall

    public init(model: AppModel, call: IncomingCall) {
        self.model = model
        ringing = call
    }

    public static let size = CGSize(width: 360, height: 176)

    public var body: some View {
        HeronThemed(preferences: model.preferences) {
            Card(look: model.looks.look(of: ringing.agentID) ?? (ringing.agentID == NamedAgent.defaultID ? model.looks.shown.heron : nil),
                 ringing: ringing, store: model.incoming)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .task { if model.looks.look(of: ringing.agentID) == nil { await model.looks.load() } }
    }

    private struct Card: View {
        let look: AgentLook?
        let ringing: IncomingCall
        let store: IncomingCallStore
        @Environment(\.heronTheme) private var theme

        var body: some View {
            VStack(spacing: Spacing.s4) {
                HStack(spacing: Spacing.s3) {
                    picture.frame(width: 64, height: 64).background(theme.accentSoft).clipShape(Circle()).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: Spacing.s1) {
                        Text("\(ringing.name) is calling").font(HeronFont.title3).foregroundStyle(theme.ink)
                        Text(ringing.why).font(HeronFont.callout).foregroundStyle(theme.ink2).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
                HStack(spacing: Spacing.s2) {
                    Button { Task { await store.answer() } } label: { Label("Answer", systemImage: "phone.fill") }.buttonStyle(HButtonStyle(.primary))
                    Button("In 10 minutes") { Task { await store.later() } }.buttonStyle(HButtonStyle(.secondary))
                        // A test call is not put off.
                        .disabled(ringing.kind == "test")
                    Spacer(minLength: 0)
                    Button { Task { await store.decline() } } label: { Label("Decline", systemImage: "phone.down.fill") }.buttonStyle(HButtonStyle(.danger))
                }
            }
            .padding(Spacing.s4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.surface, in: RoundedRectangle(cornerRadius: 18))
            .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(theme.ink3.opacity(0.35)) }
        }

        @ViewBuilder private var picture: some View {
            if let look, AvatarPicture.canDraw {
                // Drawn away from the card, which has to be there at once.
                AvatarStill(look: look, pixels: 192)
            } else {
                Image(systemName: "phone.fill").font(HeronFont.plain(.title)).foregroundStyle(theme.accent)
            }
        }
    }
}

/// Settings › Voice: when Heron may call.
struct IncomingCallSettings: View {
    let store: IncomingCallStore
    let agentName: String
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text("Calls from \(agentName)").font(HeronFont.subLabel).foregroundStyle(theme.ink3)
            note("\(agentName) can call you on this Mac and on your paired iPhone. It never rings in quiet hours, while Heron is paused, during a meeting in your calendar, or while another app uses the microphone or the camera.")
            if let choices = store.choices {
                HStack(spacing: Spacing.s3) {
                    Toggle("Call me in the morning with my day", isOn: on(choices.morning) { .morning($0) })
                    if choices.morning {
                        DatePicker("Time of the morning call", selection: Binding { Self.date(choices.morningAt) } set: { day in Task { await store.change(.morningAt(Self.time(day))) } },
                                   displayedComponents: .hourAndMinute)
                            .labelsHidden()
                            .accessibilityLabel("Time of the morning call")
                    }
                }
                if choices.morning, let why = choices.morningNote { note(why).padding(.leading, Spacing.s5) }
                if choices.morning { Toggle("On weekends too", isOn: on(choices.weekends) { .weekends($0) }).padding(.leading, Spacing.s5) }
                Toggle("Call me when something has waited 10 minutes for my answer", isOn: on(choices.waiting) { .waiting($0) })
                Toggle("Call me about urgent email from people I know", isOn: on(choices.mail) { .mail($0) })
                note("At most three urgent calls a day, half an hour apart. Nothing you say on a call approves anything: that still takes a click, or Face ID on your iPhone.")
                Button(store.isCalling ? "Calling…" : "Call me now") { Task { await store.callNow() } }
                    .buttonStyle(HButtonStyle(.secondary)).disabled(store.isCalling)
            }
            if let why = store.cannotCall { note("\(why) So \(agentName) doesn't call on its own from this Mac.") }
            if let error = store.error { Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true) }
        }
        .task { await store.load() }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
    }

    private func on(_ now: Bool, _ change: @escaping (Bool) -> IncomingCallRequest.Change) -> Binding<Bool> {
        Binding { now } set: { new in Task { await store.change(change(new)) } }
    }

    // MARK: HH:MM

    static func date(_ time: String) -> Date {
        let parts = time.split(separator: ":").compactMap { Int($0) }
        let hour = parts.first ?? 8, minute = parts.count > 1 ? parts[1] : 0
        return Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: .now) ?? .now
    }

    static func time(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 8, parts.minute ?? 0)
    }
}
