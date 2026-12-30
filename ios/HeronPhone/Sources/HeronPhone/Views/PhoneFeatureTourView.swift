#if os(iOS)
import SwiftUI

struct PhoneFeatureTourView<Control: View>: View {
    let model: PhoneModel
    @ViewBuilder let control: @MainActor (PhoneFeatureTour.Destination) -> Control
    @State private var current: PhoneFeatureTour.Goal?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @AccessibilityFocusState private var focused: Bool

    init(model: PhoneModel, start: PhoneFeatureTour.Goal? = nil,
         @ViewBuilder control: @escaping @MainActor (PhoneFeatureTour.Destination) -> Control) {
        self.model = model
        self.control = control
        _current = State(initialValue: start)
    }

    private var goals: [PhoneFeatureTour.Goal] { PhoneFeatureTour.Goal.allCases }

    var body: some View {
        let tour = PhoneFeatureTour.current(model, checkPhoneAccess: current == .phoneData && phase == .active)
        List {
            if let goal = current {
                let step = tour.step(goal)
                Section {
                    PhoneTourCard(step: step, number: goal.id + 1, count: goals.count)
                        .padding(.vertical, 8)
                }
                if !step.destinations.isEmpty {
                    Section("Open in the app") {
                        ForEach(step.destinations) { destination in control(destination) }
                    }
                }
                Section {
                    SideBySide {
                        if let previous = goal.previous {
                            Button("Previous") { current = previous }
                                .buttonStyle(WideButton(quiet: true))
                        }
                        if let next = goal.next {
                            Button("Next") { current = next }
                                .buttonStyle(WideButton())
                                .accessibilityHint(tour.step(next).title)
                        } else {
                            Button("Finish") { dismiss() }.buttonStyle(WideButton())
                        }
                    }
                    Button("All topics") { current = nil }.frame(maxWidth: .infinity, minHeight: 44)
                }
            } else {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("What can \(tour.name) do?")
                            .font(Look.panelTitle)
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityFocused($focused)
                            .onAppear { focused = true }
                        Text("Start at the beginning or pick a goal. Browsing the tour won’t change any settings.")
                            .foregroundStyle(Look.ink2)
                        Button("Start tour") { current = .pairing }.buttonStyle(WideButton())
                    }
                    .padding(.vertical, 8)
                }
                Section("Choose a goal") {
                    ForEach(goals) { goal in
                        let step = tour.step(goal)
                        Button { current = goal } label: {
                            HStack {
                                Label(step.title, systemImage: step.symbol)
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.right").font(.footnote).accessibilityHidden(true)
                            }
                            .foregroundStyle(Look.ink)
                            .frame(minHeight: 44)
                            .contentShape(.rect)
                        }
                        .accessibilityIdentifier("phone.tour.goal.\(goal.id)")
                    }
                }
            }
        }
        .id(current)
        .onChange(of: model.chosen) { _, _ in dismiss() }
        .navigationTitle("Feature tour")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(current == nil ? "Done" : "Skip tour") { dismiss() }
            }
        }
    }
}

struct PhoneTourCard: View {
    let step: PhoneFeatureTour.Step
    let number: Int
    let count: Int
    @AccessibilityFocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Step \(number) of \(count)").font(.subheadline.weight(.semibold)).foregroundStyle(Look.ink2)
                ProgressView(value: Double(number), total: Double(count)).accessibilityHidden(true)
                Text(step.title).font(Look.panelTitle)
                Label(step.status, systemImage: step.symbol).font(.callout.weight(.medium)).foregroundStyle(Look.ink2)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityFocused($focused)
            .onAppear { focused = true }
            Text(step.benefit)
            detail("What it uses", step.data)
            detail("Your choice", step.choice)
        }
        .foregroundStyle(Look.ink)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func detail(_ heading: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(heading).font(.headline).accessibilityAddTraits(.isHeader)
            Text(text).foregroundStyle(Look.ink2)
        }
    }
}
#endif
