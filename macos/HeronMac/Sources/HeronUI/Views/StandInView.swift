import SwiftUI
import HeronText
import HeronCore

/// Sentences about the score, apart from the view so that tests can read them.
enum StandInWords {
    static func verdict(_ score: StandInReport.Score, agent: String = "Heron") -> String {
        let yes = "Always guessing yes would have got \(score.yes) right."
        return switch score.verdict {
        case .early: "Too early to say. It takes at least 20 answers, 5 of them no."
        case .noBetter: "\(yes) So \(agent) doesn't know you better than that yet."
        case .ahead: "\(yes) \(agent) is ahead, but that could still be luck."
        case .better: "\(yes) \(agent) does better, by more than luck explains."
        }
    }

    /// What the guesses still to be made take.
    static func work(_ report: StandInReport, agent: String = "Heron") -> String {
        guard report.toGuess > 0 else {
            return report.answered == 0 ? "\(agent) hasn't asked you anything yet. It guesses as soon as it does." : "Every question so far has been guessed."
        }
        let questions = report.toGuess == 1 ? "1 question" : "\(report.toGuess) questions"
        let calls = report.calls == 1 ? "1 request" : "\(report.calls) requests"
        let price = report.dollars.map { $0 < 0.01 ? ", less than $0.01" : String(format: ", about $%.2f", $0) } ?? ""
        return "\(questions) to guess. That takes \(calls) to your AI model\(price)."
    }

    static func result(_ guess: StandInReport.Guess, agent: String = "Heron") -> String {
        let said = guess.answer ? "yes" : "no"
        return guess.isRight ? "You said \(said), as \(agent) guessed." : "You said \(said). \(agent) guessed \(guess.guess ? "yes" : "no"), \(guess.sure)% sure."
    }

    static func waiting(_ count: Int) -> String {
        count == 1 ? "1 guess waits for your answer. You see it once you have answered." : "\(count) guesses wait for your answers. You see each one once you have answered."
    }
}

/// How often Heron guesses what the owner answers. The first step towards Heron standing in for them.
struct StandInView: View {
    @Bindable var model: AppModel
    @State private var confirmsForget = false
    @Environment(\.heronTheme) private var theme

    private var store: StandInStore { model.standIn }
    private var report: StandInReport { store.report }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { store.isOpen = false } label: { Label("Memory", systemImage: "chevron.left") }
                .buttonStyle(HButtonStyle(.link)).keyboardShortcut(.cancelAction)
                .padding(.horizontal, Spacing.s6).padding(.top, Spacing.s4)
            ScreenScaffold(loading: !store.hasLoaded, failure: store.hasLoaded && report == StandInReport() ? store.error : nil, isEmpty: !store.hasLoaded, empty: EmptyView()) {
                VStack(alignment: .leading, spacing: Spacing.s5) {
                    VStack(alignment: .leading, spacing: Spacing.s2) {
                        Text("How well I know you").font(HeronFont.title).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
                        Text("\(model.agentName) guesses what you answer when it asks you something, then compares. A guess does nothing: \(model.agentName) still asks you every time.")
                            .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                    }
                    if report.score.total > 0 { score }
                    control
                    if !report.kinds.isEmpty { kinds }
                    if !report.guesses.isEmpty { guesses }
                }
            }
        }
        .task { await store.load() }
        .confirmationDialog("Delete every guess?", isPresented: $confirmsForget) {
            Button("Delete guesses", role: .destructive) { Task { await store.forget() } }
        } message: {
            Text("Your own answers stay. The score starts again from nothing.")
        }
    }

    private var score: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            Text("\(report.score.right) of \(report.score.total) right").font(HeronFont.title2).monospacedDigit().foregroundStyle(theme.ink)
            Text(StandInWords.verdict(report.score, agent: model.agentName)).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            share("When you said yes", report.score.yesRight, of: report.score.yes)
            share("When you said no", report.score.noRight, of: report.score.no)
            if report.before > 0 {
                Text(report.before == 1 ? "1 of these was guessed before you answered." : "\(report.before) of these were guessed before you answered.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink3)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).heronCard()
    }

    private func share(_ title: String, _ right: Int, of total: Int) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            HStack {
                Text(title).foregroundStyle(theme.ink)
                Spacer()
                Text("\(right) of \(total)").monospacedDigit().foregroundStyle(theme.ink2)
            }
            GeometryReader { space in
                Capsule().fill(theme.raised)
                    .overlay(alignment: .leading) { Capsule().fill(theme.accent).frame(width: total == 0 ? 0 : space.size.width * CGFloat(right) / CGFloat(total)) }
            }
            .frame(height: 6)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(right) of \(total) guessed right")
    }

    private var control: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            Text(StandInWords.work(report, agent: model.agentName)).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
            if report.waiting > 0 { small(StandInWords.waiting(report.waiting)) }
            if !report.on {
                small("Once this is on, questions you were asked go to your AI model: mail suggestions, commands and file names among them, with your earlier answers and what Memory knows about you. Passwords and keys are left out. New questions are guessed as they come.")
            }
            HPicker("At most", selection: Binding(get: { report.daily }, set: { daily in Task { await store.setDaily(daily) } })) {
                ForEach(Set([20, 50, 100, 200, 500, report.daily]).sorted(), id: \.self) { Text("\($0) guesses a day").tag($0) }
            }
            .fixedSize().disabled(store.isGuessing)
            HStack(spacing: Spacing.s2) {
                if store.isGuessing {
                    ProgressView().controlSize(.small)
                    Text("Guessing…").foregroundStyle(theme.ink2)
                    Button("Stop") { store.stop() }.buttonStyle(HButtonStyle(.secondary))
                } else if !report.on {
                    Button("Start guessing") { Task { await store.start() } }.buttonStyle(HButtonStyle(.primary))
                } else {
                    if report.toGuess > 0 {
                        Button("Guess now") { Task { await store.guess() } }.buttonStyle(HButtonStyle(.primary)).disabled(report.leftToday == 0)
                    }
                    Button("Turn guessing off") { Task { await store.turnOff() } }.buttonStyle(HButtonStyle(.secondary))
                }
                if !report.on && report.hasGuesses && !store.isGuessing {
                    Button("Delete guesses…") { confirmsForget = true }.buttonStyle(HButtonStyle(.secondary))
                }
            }
            .disabled(store.saving)
            if let note = report.note { small(note) }
            if let error = store.error { Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true) }
        }
        .frame(maxWidth: .infinity, alignment: .leading).heronCard()
    }

    private func small(_ text: String) -> some View {
        Text(text).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
    }

    private var kinds: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("The latest guesses, by kind")
            RowGroup {
                ForEach(report.kinds) { row in
                    if row.id != report.kinds.first?.id { RowDivider() }
                    HStack {
                        Text(row.kind).foregroundStyle(theme.ink)
                        Spacer()
                        Text(row.no == 0 ? "\(row.right) of \(row.last) right" : "\(row.right) of \(row.last) right, caught \(row.noRight) of \(row.no) no answers")
                            .monospacedDigit().foregroundStyle(theme.ink2)
                    }
                    .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private var guesses: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            HStack {
                SectionLabel(store.showsAll ? "Every guess" : "What it got wrong")
                Spacer()
                HCheckbox(isOn: Bindable(store).showsAll, label: "Show right ones too")
            }
            if store.shown.isEmpty {
                small("Nothing so far.")
            } else {
                RowGroup {
                    ForEach(store.shown) { guess in
                        if guess.id != store.shown.first?.id { RowDivider() }
                        StandInRow(guess: guess, agent: model.agentName)
                    }
                }
            }
        }
    }
}

private struct StandInRow: View {
    let guess: StandInReport.Guess
    let agent: String
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            Text(verbatim: guess.title).foregroundStyle(theme.ink).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            Text(StandInWords.result(guess, agent: agent)).font(HeronFont.callout).foregroundStyle(guess.isRight ? theme.ink2 : theme.ink).fixedSize(horizontal: false, vertical: true)
            if !guess.why.isEmpty {
                Text(verbatim: "\(agent)'s reason: \(guess.why)").font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Spacing.s2) {
                HTag(guess.before ? "Guessed before you answered" : "Guessed later, without your answer")
                if guess.outside { HTag("Outside content", tone: .outside) }
            }
        }
        .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
