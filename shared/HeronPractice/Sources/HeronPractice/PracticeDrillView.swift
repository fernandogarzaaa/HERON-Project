#if os(macOS) || os(iOS)
import HeronText
import SwiftUI

@MainActor
public struct PracticeDrillsButton: View {
    private enum Destination: Int, Identifiable {
        case drills, cards
        var id: Int { rawValue }
    }

    private let store: PracticeStore?
    private let owner: String
    @State private var destination: Destination?

    public init(store: PracticeStore?, owner: String? = nil) {
        self.store = store
        self.owner = owner ?? ProcessInfo.processInfo.environment["HERON_HOME"] ?? "local"
    }

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack { buttons }.fixedSize()
            VStack(alignment: .leading) { buttons }
        }
        .buttonStyle(.bordered)
        .sheet(item: $destination) { destination in
            switch destination {
            case .drills: DrillShelf()
            case .cards: ObjectionDeckView(store: store, owner: owner)
            }
        }
    }

    @ViewBuilder private var buttons: some View {
        Button { destination = .drills } label: {
            Label("Offline drills", systemImage: "text.bubble").nativeWords()
        }
        .accessibilityHint("Practice an interview or pitch in English or Spanish on this device.")
        Button { destination = .cards } label: {
            Label("Objection cards", systemImage: "rectangle.stack").nativeWords()
        }
    }
}

@MainActor
private struct DrillShelf: View {
    @State private var language = PracticeDrill.Language.english
    @State private var feedback = PracticeDrill.Language.english
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Three questions. No microphone or account needed. Your answers disappear when you leave the drill.")
                        .foregroundStyle(.secondary)
                    HPicker("Answer in", selection: $language) {
                        ForEach(PracticeDrill.Language.allCases, id: \.self) { Text($0.name).tag($0) }
                    }
                    if language == .other {
                        Text("You’ll see English prompts and a transcript without scores.").font(HeronText.callout)
                    } else {
                        languagePicker($feedback)
                    }
                    route("Interview warm-up", "Talk about work you did and the result.", "person.crop.rectangle") {
                        PracticeDrillView(drill: .init(topic: .interview, language: language, feedback: feedback))
                    }
                    route("Pitch practice", "Explain the problem and ask for the next step.", "person.2") {
                        PracticeDrillView(drill: .init(topic: .pitch, language: language, feedback: feedback))
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle("Offline drills")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(words: "Done") { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 490, idealWidth: 560, minHeight: 480, idealHeight: 560)
        #endif
    }

    private func route<Destination: View>(_ title: String, _ subtitle: String, _ icon: String,
                                          @ViewBuilder destination: () -> Destination) -> some View {
        NavigationLink(destination: destination()) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(HeronText.title2).foregroundStyle(Color.accentColor)
                    .frame(width: 32).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(HeronText.headline)
                    Text(subtitle).font(HeronText.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .padding(14)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 14))
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(.plain)
    }
}

@MainActor private func languagePicker(_ feedback: Binding<PracticeDrill.Language>) -> some View {
    HPicker("Feedback", selection: feedback) {
        Text("English").tag(PracticeDrill.Language.english)
        Text("Español").tag(PracticeDrill.Language.spanish)
    }
}

@MainActor
private struct PracticeDrillView: View {
    @State var drill: PracticeDrill
    @State private var draft = ""
    @State private var rewriting: UUID?
    @State private var fallback = false
    @State private var example = false
    @FocusState private var typing: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let prompt = drill.prompt {
                    exercise(prompt: prompt)
                } else if drill.language != .other {
                    languagePicker($drill.feedback)
                    score
                }
                if !drill.entries.isEmpty { transcript }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle(drill.topic == .pitch
                         ? drill.language.text("Pitch", "Propuesta")
                         : drill.language.text("Interview", "Entrevista"))
        .task(id: rewriting) { [request = rewriting] in
            guard let request, request == rewriting, !drill.isComplete, !Task.isCancelled else { return }
            let step = drill.entries.count
            let question = drill.questions[step]
            let proposed = try? await DrillQuestionWriter.alternate(for: question, in: drill.language)
            guard !Task.isCancelled, request == rewriting, step == drill.entries.count else { return }
            fallback = !drill.useAlternate(proposed ?? "", step: step)
            rewriting = nil
        }
    }

    @ViewBuilder private func exercise(prompt: String) -> some View {
        let language = drill.language
        let step = drill.entries.count
        let question = drill.questions[step]
        ProgressView(value: Double(step + 1), total: Double(drill.questions.count)) {
            Text(language.text("Question \(step + 1) of \(drill.questions.count)", "Pregunta \(step + 1) de \(drill.questions.count)"))
        }
        Text(prompt).font(HeronText.title2.weight(.medium)).accessibilityAddTraits(.isHeader)
        if drill.alternate != nil {
            Button(words: language.text("Restore original question", "Volver a la pregunta original")) { drill.restoreQuestion() }
        } else if rewriting != nil {
            ProgressView(language.text("Rephrasing on this device…", "Reformulando en este dispositivo…"))
            Button(words: language.text("Use original question", "Usar la pregunta original")) {
                rewriting = nil
                typing = true
            }
            .accessibilityHint(Text(language.text("Stop rephrasing and type your answer.",
                                                  "Cancela la reformulación y escribe tu respuesta.")))
        } else if fallback {
            Text(language.text("Rephrasing is unavailable. Keep using the original question.",
                               "No se pudo reformular. Sigue con la pregunta original."))
                .font(HeronText.callout).foregroundStyle(.secondary)
        } else if DrillQuestionWriter.available(for: language) {
            Button(words: language.text("Rephrase on this device", "Reformular en este dispositivo")) { rewriting = UUID() }
                .disabled(!draft.isEmpty)
        }
        DisclosureGroup(language.text("Example answer", "Ejemplo de respuesta"), isExpanded: $example) {
            Text(question.example).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
        }
        TextField(language.text("Your answer", "Tu respuesta"), text: $draft, axis: .vertical)
            .lineLimit(3...8).textFieldStyle(.roundedBorder)
            .focused($typing).disabled(rewriting != nil)
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.unicodeScalars.count > 6_000 {
            Text(language.text("Use up to 6,000 characters.", "Usa hasta 6.000 caracteres.")).foregroundStyle(.red)
        }
        let last = step + 1 == drill.questions.count
        Button(words: last ? language.text("Finish drill", "Terminar") : language.text("Next question", "Siguiente pregunta")) {
            guard drill.answer(text) else { return }
            typing = false
            example = false
            fallback = false
            draft = ""
        }
        .buttonStyle(.borderedProminent)
        .disabled(text.isEmpty || text.unicodeScalars.count > 6_000 || rewriting != nil)
    }

    @ViewBuilder private var score: some View {
        let language = drill.feedback
        if let checks = drill.checks {
            let count = checks.filter { $0.evidence != nil }.count
            Text(language.text("Phrases found · \(count) of \(checks.count)", "Frases encontradas · \(count) de \(checks.count)"))
                .font(HeronText.headline).accessibilityAddTraits(.isHeader)
            Text(language.text("These checks look for phrases. They can miss context.",
                               "Estos indicadores buscan frases y pueden pasar por alto el contexto."))
                .font(HeronText.callout).foregroundStyle(.secondary)
            ForEach(checks) { goal in
                Label {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(goal.title).font(HeronText.headline)
                        if let words = goal.evidence, let turn = goal.turn {
                            Text(language.text("Answer \(turn + 1)", "Respuesta \(turn + 1)")).font(HeronText.caption)
                            Text("“\(words)”").textSelection(.enabled)
                        } else {
                            Text(goal.tip).foregroundStyle(.secondary)
                        }
                    }
                } icon: {
                    Image(systemName: goal.evidence == nil ? "circle" : "checkmark.circle.fill")
                        .foregroundStyle(goal.evidence == nil ? Color.secondary : .accentColor)
                }
                .accessibilityElement(children: .combine)
            }
        } else {
            Text(language.text("No reliable phrase match. Review the transcript below.",
                               "No se identificaron frases con suficiente certeza. Revisa la transcripción."))
        }
    }

    @ViewBuilder private var transcript: some View {
        let language = drill.language == .other ? drill.language : drill.feedback
        Divider()
        Text(language.text("Transcript", "Transcripción")).font(HeronText.headline).accessibilityAddTraits(.isHeader)
        ForEach(drill.entries) { entry in
            VStack(alignment: .leading, spacing: 5) {
                Text(entry.prompt).fontWeight(.medium)
                Text(entry.answer).textSelection(.enabled)
            }
        }
    }
}
#endif
