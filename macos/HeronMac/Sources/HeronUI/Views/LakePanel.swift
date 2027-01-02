import SwiftUI
import HeronText
import HeronCore

/// Under the lake: why it looks the way it does, Focus together, and the owner's choices. It says in words everything the
/// picture shows, because VoiceOver passes the picture by.
struct LakePanel: View {
    let store: LakeStore
    let day: LakeDay
    let agentName: String
    @State private var isOpen = false
    @State private var minutes = 25
    @Environment(\.heronTheme) private var theme

    private static let places = [("north", "Four seasons, north of the equator"), ("south", "Four seasons, south of the equator"),
                                 ("rain_from_may", "Dry and rainy, with rain from May"), ("rain_from_november", "Dry and rainy, with rain from November")]

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            focus
            DisclosureGroup(isExpanded: $isOpen) {
                VStack(alignment: .leading, spacing: Spacing.s3) {
                    reasons
                    choices
                }
                .padding(.top, Spacing.s2)
                .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Text("\(day.weatherName). \(day.seasonName).").foregroundStyle(theme.ink2)
            }
            if let failure = store.failure {
                Text("That did not work. \(failure)").font(HeronFont.callout).foregroundStyle(theme.danger)
            }
        }
    }

    @ViewBuilder private var focus: some View {
        if let until = day.focus.until {
            HStack(spacing: Spacing.s3) {
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    Text(FocusWords.left(until: until, now: context.date, agentName: agentName)).foregroundStyle(theme.ink)
                }
                Button("Stop") { Task { await store.send(.stopFocus) } }.buttonStyle(HButtonStyle(.secondary))
            }
        } else {
            VStack(alignment: .leading, spacing: Spacing.s2) {
                HStack(spacing: Spacing.s3) {
                    Button("Focus with \(agentName)") { Task { await store.send(.focus(minutes: minutes)) } }.buttonStyle(HButtonStyle(.secondary))
                    HPicker("How long", selection: $minutes) {
                        ForEach(FocusWords.lengths, id: \.self) { Text("\($0) minutes").tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                Text(FocusWords.resting(day.focus, agentName: agentName)).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var reasons: some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            reason(day.weatherName, day.why)
            ForEach(day.visitors) { reason($0.name, $0.why) }
            ForEach(day.focus.grown) { reason($0.name, $0.why) }
        }
    }

    private func reason(_ name: String, _ why: String) -> some View {
        (Text(name + ". ").fontWeight(.semibold).foregroundStyle(theme.ink) + Text(why).foregroundStyle(theme.ink2))
            .font(HeronFont.callout)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var choices: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            HPicker("Seasons", selection: Binding(get: { day.choices.place ?? "" }, set: { new in change(.place(new.isEmpty ? nil : new)) })) {
                Text(ownPlace).tag("")
                ForEach(Self.places, id: \.0) { Text($0.1).tag($0.0) }
            }
            .fixedSize()
            Toggle("Always cheerful: no rain, clouds or fog, however busy the day is",
                   isOn: Binding(get: { day.choices.cheerful }, set: { change(.cheerful($0)) }))
            Toggle("Free agents chat with each other in the office. It costs nothing.",
                   isOn: Binding(get: { day.choices.smallTalk }, set: { change(.smallTalk($0)) }))
        }
    }

    private var ownPlace: String {
        guard day.choices.place == nil, let found = Self.places.first(where: { $0.0 == day.place }) else { return "From my time zone" }
        return "From my time zone (\(found.1.prefix(1).lowercased() + found.1.dropFirst()))"
    }

    private func change(_ request: LakeRequest) { Task { await store.send(request) } }
}
