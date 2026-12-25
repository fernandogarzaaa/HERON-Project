import SwiftUI
import HeronAvatar
import HeronCore

/// The practice room: what to rehearse and with whom, then the feedback on it, and past practices.
struct PracticeView: View {
    @Bindable var model: AppModel

    private var store: PracticeStore { model.practice }

    var body: some View {
        ScreenScaffold(loading: store.loadState.isLoading, failure: store.room.kinds.isEmpty ? store.loadState.failureText : nil,
                       isEmpty: store.room.kinds.isEmpty, empty: EmptyView()) {
            if let practice = store.shown {
                PracticeResult(store: store, practice: practice)
            } else {
                PracticeSetupForm(store: store)
            }
        }
        .task { if store.loadState != .loaded { await store.load() } }
    }
}

private struct PracticeProblem: View {
    let text: String
    @Environment(\.heronTheme) private var theme
    var body: some View {
        Text(text).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: Setting up

private struct PracticeSetupForm: View {
    @Bindable var store: PracticeStore
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s5) {
            Text("Rehearse a conversation out loud on a call with a character. Afterwards you see what worked and what to change, in your own words.")
                .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            if let note = store.note { PracticeProblem(text: note) }
            Picker("What to practice", selection: $store.kindID) {
                ForEach(store.room.kinds) { Text($0.title).tag($0.id) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            .accessibilityLabel("What to practice")
            subject
            people
            HStack(spacing: Spacing.s4) {
                Picker("Length", selection: $store.minutes) {
                    ForEach([5, 10, 15, 20], id: \.self) { Text("\($0) minutes").tag($0) }
                }
                .fixedSize()
                Button(store.person.map { "Call \($0.name)" } ?? "Call") { Task { await store.start() } }
                    .buttonStyle(HButtonStyle(.primary)).disabled(!store.canStart)
            }
            Text("The characters are invented. What you write here and what you say goes to your AI model, which plays the character. The words are kept on this Mac until you delete them. Your voice is not recorded.")
                .font(HeronFont.callout).foregroundStyle(theme.ink3).fixedSize(horizontal: false, vertical: true)
            if !store.room.practices.isEmpty { past }
        }
    }

    @ViewBuilder private var subject: some View {
        if let kind = store.kind {
            VStack(alignment: .leading, spacing: Spacing.s2) {
                Text(kind.ask).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
                TextField(kind.ask, text: $store.about, axis: .vertical)
                    .lineLimit(3...10).textFieldStyle(.roundedBorder).labelsHidden()
                    .accessibilityLabel(kind.ask)
                Text("For example: \(kind.example)").font(HeronFont.callout).foregroundStyle(theme.ink3).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var people: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text("Who do you want to face?").font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: Spacing.s3, alignment: .top)], alignment: .leading, spacing: Spacing.s3) {
                ForEach(store.room.people) { person in
                    PersonCard(person: person, isChosen: person.id == store.personID) { store.personID = person.id }
                }
            }
        }
    }

    private var past: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Past practices")
            RowGroup {
                ForEach(store.room.practices) { item in
                    if item.id != store.room.practices.first?.id { RowDivider() }
                    PastPractice(store: store, item: item)
                }
            }
        }
    }
}

private struct PersonCard: View {
    let person: PracticePerson
    let isChosen: Bool
    let choose: () -> Void
    @Environment(\.heronTheme) private var theme

    var body: some View {
        Button(action: choose) {
            HStack(alignment: .top, spacing: Spacing.s3) {
                AgentPortrait(look: person.look, size: 52)
                VStack(alignment: .leading, spacing: 2) {
                    Text(person.name).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
                    Text(person.manner).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .multilineTextAlignment(.leading)
            .padding(Spacing.s3)
            .frame(maxWidth: .infinity, minHeight: 84, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(isChosen ? theme.accentSoft : theme.surface))
            .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).stroke(isChosen ? theme.accent : theme.hairline, lineWidth: isChosen ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

private struct PastPractice: View {
    let store: PracticeStore
    let item: PracticeSummary
    @Environment(\.heronTheme) private var theme

    private var title: String { "\(store.title(ofKind: item.kind)) with \(store.person(item.person)?.name ?? "a character")" }
    private var when: String { Date(timeIntervalSince1970: TimeInterval(item.startedAt)).formatted(date: .abbreviated, time: .shortened) }

    var body: some View {
        Button { Task { await store.open(item.id) } } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(title).foregroundStyle(theme.ink)
                    Spacer(minLength: Spacing.s2)
                    Text(when).font(HeronFont.callout).foregroundStyle(theme.ink3)
                }
                Text(item.headline ?? item.about).font(HeronFont.callout).foregroundStyle(theme.ink2).lineLimit(2)
            }
            .padding(Spacing.s3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: Afterwards

struct PracticeResult: View {
    let store: PracticeStore
    let practice: Practice
    @Environment(\.heronTheme) private var theme
    @State private var showsLines = false
    @State private var isDeleting = false

    private var name: String { store.person(practice.person)?.name ?? "The character" }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s5) {
            Button { store.close() } label: { Label("All practices", systemImage: "chevron.left") }.buttonStyle(HButtonStyle(.secondary))
            HStack(alignment: .top, spacing: Spacing.s4) {
                if let look = store.person(practice.person)?.look { AgentPortrait(look: look, size: 64) }
                VStack(alignment: .leading, spacing: Spacing.s1) {
                    Text("\(store.title(ofKind: practice.kind)) with \(name)").font(HeronFont.title).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
                    Text(practice.about).font(HeronFont.callout).foregroundStyle(theme.ink3).lineLimit(3)
                }
            }
            if let note = store.note { Text(note).foregroundStyle(theme.ink2) }
            feedback
            numbers
            transcript
            HStack(spacing: Spacing.s2) {
                Button("Practice this again") { store.repeatShown() }.buttonStyle(HButtonStyle(.primary)).disabled(store.isWritingFeedback)
                Button("Delete…") { isDeleting = true }.buttonStyle(HButtonStyle(.secondary)).disabled(store.isWritingFeedback)
            }
        }
        .confirmationDialog("Delete this practice?", isPresented: $isDeleting) {
            Button("Delete", role: .destructive) { Task { await store.delete(practice.id) } }
        } message: {
            Text("What was said and the feedback are removed from this Mac.")
        }
    }

    @ViewBuilder private var feedback: some View {
        if let feedback = practice.feedback {
            Text(feedback.summary).font(HeronFont.title3).foregroundStyle(theme.ink).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if !feedback.good.isEmpty { points("What worked", feedback.good) }
            if !feedback.better.isEmpty { points("What to change", feedback.better) }
            if !feedback.next.isEmpty {
                VStack(alignment: .leading, spacing: Spacing.s2) {
                    SectionLabel("Next time")
                    Text(feedback.next).foregroundStyle(theme.ink).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
        } else if store.isWritingFeedback {
            HStack(spacing: Spacing.s2) {
                ProgressView().controlSize(.small)
                Text("Reading what you said. This can take a minute.").foregroundStyle(theme.ink2)
            }
        } else {
            if let problem = store.feedbackProblem { PracticeProblem(text: problem) }
            Button("Get the feedback") { Task { await store.writeFeedback() } }.buttonStyle(HButtonStyle(.primary))
        }
    }

    private func points(_ title: String, _ points: [PracticePoint]) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel(title)
            ForEach(Array(points.enumerated()), id: \.offset) { _, point in
                VStack(alignment: .leading, spacing: Spacing.s2) {
                    Text("“\(point.quote)”").font(HeronFont.body.italic()).foregroundStyle(theme.ink)
                        .padding(.leading, Spacing.s3)
                        .overlay(alignment: .leading) { Rectangle().fill(theme.accent).frame(width: 2) }
                        .accessibilityLabel("You said: \(point.quote)")
                    Text(point.note).foregroundStyle(theme.ink2)
                    if !point.instead.isEmpty {
                        (Text("Try: ").fontWeight(.semibold) + Text(point.instead)).foregroundStyle(theme.ink)
                    }
                }
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .heronCard()
            }
        }
    }

    private var numbers: some View {
        let n = practice.numbers
        var facts = ["You said \(n.yourShare)% of the words.", "Your longest answer was \(n.longestAnswer) words."]
        facts.append(n.questions == 1 ? "You asked 1 question." : "You asked \(n.questions) questions.")
        if n.hedges > 0 { facts.append("You softened what you said \(n.hedges == 1 ? "once" : "\(n.hedges) times"), with words like “maybe” or “I think”.") }
        if n.cutIn > 0 { facts.append("You cut in \(n.cutIn == 1 ? "once" : "\(n.cutIn) times").") }
        return VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Counted")
            Text(facts.joined(separator: " ")).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var transcript: some View {
        DisclosureGroup("What was said", isExpanded: $showsLines) {
            VStack(alignment: .leading, spacing: Spacing.s2) {
                ForEach(Array(practice.lines.enumerated()), id: \.offset) { _, line in
                    (Text((line.you ? "You" : name) + ": ").fontWeight(.semibold) + Text(line.text))
                        .foregroundStyle(line.you ? theme.ink : theme.ink2)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, Spacing.s2)
        }
    }
}

// MARK: The call

/// The practice itself, over the whole window: the character fills the picture as on a video call.
struct PracticeCallView: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @Environment(\.heronSnapshotMode) private var snapshotMode

    private var store: PracticeStore { model.practice }
    private var person: PracticePerson? { store.practice.flatMap { store.person($0.person) } ?? store.person }

    var body: some View {
        ZStack {
            CallBackdrop()
            if let person, AvatarPicture.canDraw {
                CallFigure(look: person.look, mood: store.phase.mood, framing: .call, voice: store)
            }
            VStack(spacing: Spacing.s3) {
                HStack(alignment: .top) {
                    who
                    Spacer()
                }
                Spacer(minLength: 0)
                if let caption {
                    Text(caption).font(HeronFont.title3).multilineTextAlignment(.center).lineLimit(3).truncationMode(.head)
                        .modifier(OnPicture()).frame(maxWidth: 620)
                }
                if hasNotes { notes }
                controls
                Text("Practice with an invented character. Your voice is not recorded.")
                    .font(HeronFont.foot).multilineTextAlignment(.center).modifier(OnPicture())
            }
            .padding(Spacing.s4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Practice call with \(person?.name ?? "a character")")
    }

    private var who: some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            Text(person?.name ?? "").font(HeronFont.title2)
            HStack(spacing: Spacing.s2) {
                Text(store.phase.line)
                if let practice = store.practice {
                    if snapshotMode {
                        Text("0:00 of \(practice.minutes):00").monospacedDigit()
                    } else {
                        Text("\(Text(timerInterval: Date(timeIntervalSince1970: TimeInterval(practice.startedAt))...Date.distantFuture, countsDown: false)) of \(practice.minutes):00")
                            .monospacedDigit()
                    }
                }
            }
            .font(HeronFont.callout)
        }
        .modifier(OnPicture())
    }

    private var caption: String? {
        if let saying = model.audio.saying { return saying }
        let words = [store.pending, store.hearing].filter { !$0.isEmpty }.joined(separator: " ")
        return words.isEmpty ? nil : "You: \(words)"
    }

    private var hasNotes: Bool { store.problem != nil || model.voice.echoLine != nil || model.audio.voiceLine != nil }

    private var notes: some View {
        VStack(spacing: Spacing.s2) {
            if let problem = store.problem {
                HStack(spacing: Spacing.s2) {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(theme.danger)
                    if !store.pending.isEmpty { Button("Try again") { store.send() }.buttonStyle(HButtonStyle(.secondary)) }
                }
            }
            if let line = model.voice.echoLine {
                let fine = model.voice.sparesHeadset
                Label(fine ? line : "\(line) Headphones help.", systemImage: "speaker.wave.2").foregroundStyle(fine ? theme.ink3 : theme.danger)
            }
            if let line = model.audio.voiceLine { Text(line).foregroundStyle(theme.ink3) }
        }
        .font(HeronFont.callout)
        .fixedSize(horizontal: false, vertical: true)
        .padding(Spacing.s3)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 10))
        .frame(maxWidth: 560)
    }

    private var controls: some View {
        HStack(spacing: Spacing.s3) {
            Button { store.setMuted(!store.isMuted) } label: {
                Label(store.isMuted ? "Unmute" : "Mute", systemImage: store.isMuted ? "mic.slash.fill" : "mic.fill")
            }
            .buttonStyle(HButtonStyle(.secondary)).disabled(store.isConnecting)
            Button { Task { await store.end() } } label: {
                Label(store.isConnecting ? "Cancel" : "End and get feedback", systemImage: "phone.down.fill")
            }
            .buttonStyle(HButtonStyle(.danger))
        }
        .padding(Spacing.s2)
        .background(theme.surface.opacity(0.94), in: RoundedRectangle(cornerRadius: 14))
    }
}
