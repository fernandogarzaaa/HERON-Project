#if os(iOS)
import SwiftUI

/// Quiet hours as the owner's day on a bar, with the night at both ends.
struct QuietView: View {
    let model: PhoneModel
    /// What is on the bar while it is dragged and until the computer has it.
    @State private var draft: QuietDay?
    @State private var checked: UUID?
    @Environment(\.scenePhase) private var scenePhase

    private var active: UUID? {
        guard scenePhase == .active, model.isDemo || model.status == .awake else { return nil }
        return model.linkSelection
    }

    private var canEdit: Bool {
        active != nil && checked == active && model.canEditQuietHours
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if active != nil { status }
                if let hours = model.quietHours { content(hours) }
                AwayNote(model: model)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(20)
        }
        .foregroundStyle(Look.ink).background(Look.window)
        .navigationTitle("Quiet hours").navigationBarTitleDisplayMode(.inline)
        .task(id: active) { await refresh() }
    }

    private func refresh() async {
        draft = nil
        checked = nil
        guard let current = active else { return }
        await model.loadQuietHours()
        if !Task.isCancelled { checked = current }
    }

    @ViewBuilder
    private var status: some View {
        switch model.quietPhase {
        case .saving: ProgressView("Saving quiet hours…")
        case .idle, .checking: ProgressView("Checking quiet hours…")
        case .failed(let message):
            Text(message).foregroundStyle(Look.danger)
            if model.quietHours != nil {
                Text("Showing the last schedule your Mac confirmed.").foregroundStyle(Look.ink2)
            }
            Button("Refresh quiet hours") { Task { await refresh() } }
        case .ready: EmptyView()
        }
    }

    @ViewBuilder
    private func content(_ hours: QuietHours) -> some View {
        let day = draft ?? QuietDay(hours)
        if hours.readOnly == true {
            Label(QuietHours.viewOnlyMessage, systemImage: "eye")
                .font(.subheadline).foregroundStyle(Look.ink2)
        }
        Toggle("Quiet hours", isOn: Binding { day != nil } set: { save($0 ? .usual : nil) })
            .fontWeight(.semibold)
            .disabled(!canEdit)
        if let day {
            Text("Quiet from \(QuietDay.words(day.sleep)) to \(QuietDay.words(day.wake))").font(Look.panelTitle).monospacedDigit().contentTransition(.numericText())
            QuietBar(day: day, move: { if canEdit { draft = $0 } }, done: {
                if let draft { save(draft) }
            })
            .disabled(!canEdit)
        }
        VStack(alignment: .leading, spacing: 8) {
            Text("In quiet hours, news arrives without a sound and no agent calls you.")
            Text("Questions that wait for your yes and urgent news still make a sound.").foregroundStyle(Look.ink2)
            if let offset = hours.utcOffset, offset != TimeZone.current.secondsFromGMT() {
                Text("These are the times at your computer. This phone is in another time zone.").foregroundStyle(Look.ink2)
            }
        }
        .font(.subheadline)
    }

    private func save(_ new: QuietDay?) {
        guard canEdit, let selection = active else { return }
        Task {
            guard selection == active, canEdit else { return }
            // What the computer has is what is shown, also when it didn't take the new hours.
            await model.setQuiet(new)
            if selection == active { draft = nil }
        }
    }
}

private struct QuietBar: View {
    let day: QuietDay
    let move: (QuietDay) -> Void
    let done: () -> Void
    @State private var width = 1.0

    private enum End { case wake, sleep }
    private static let height = 64.0

    var body: some View {
        VStack(spacing: 8) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 20).fill(Color(hex: 0x17293A))
                ForEach(Array(day.day.enumerated()), id: \.offset) { _, part in
                    RoundedRectangle(cornerRadius: 16).fill(LinearGradient(colors: [Color(hex: 0xF3C98B), Color(hex: 0x8FC1E3), Color(hex: 0xCC7650)], startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(0, x(part.upperBound) - x(part.lowerBound))).padding(.vertical, 5).offset(x: x(part.lowerBound))
                }
                handle(.wake, "sunrise.fill", "Quiet hours end", day.wake)
                handle(.sleep, "moon.fill", "Quiet hours begin", day.sleep)
            }
            .frame(height: Self.height)
            .coordinateSpace(.named("bar"))
            .onGeometryChange(for: Double.self) { $0.size.width } action: { width = max(1, $0) }
            HStack {
                ForEach([0, 8 * 60, 16 * 60, 24 * 60], id: \.self) { place in
                    Text(QuietDay.words(place)).font(.caption).foregroundStyle(Look.ink2)
                    if place < 24 * 60 { Spacer() }
                }
            }
            .accessibilityHidden(true)
        }
    }

    private func x(_ place: Int) -> Double { Double(place) / Double(QuietDay.whole) * width }

    private func moved(_ end: End, to place: Int) -> QuietDay {
        var new = day
        switch end {
        case .wake: new.moveWake(to: place)
        case .sleep: new.moveSleep(to: place)
        }
        return new
    }

    private func handle(_ end: End, _ symbol: String, _ name: String, _ place: Int) -> some View {
        Image(systemName: symbol).font(.body.weight(.semibold)).foregroundStyle(Color(hex: 0x17293A))
            .frame(width: 36, height: Self.height - 10).background(.white, in: .rect(cornerRadius: 14)).shadow(color: .black.opacity(0.25), radius: 4, y: 2)
            .frame(width: 48, height: Self.height).contentShape(.rect)
            // The knob stays on the bar at either end, so it stands beside its time and not over it.
            .offset(x: min(max(x(place) - 24, -6), width - 42))
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("bar"))
                .onChanged { drag in
                    let new = moved(end, to: Int(drag.location.x / width * Double(QuietDay.whole)))
                    guard new != day else { return }
                    Buzz.water()
                    move(new)
                }
                .onEnded { _ in done() })
            .accessibilityElement()
            .accessibilityLabel(name).accessibilityValue(QuietDay.words(place))
            .accessibilityAdjustableAction { way in
                let new = moved(end, to: place + (way == .increment ? QuietDay.step : -QuietDay.step))
                guard new != day else { return }
                move(new)
                done()
            }
    }
}
#endif
