#if os(macOS) || os(iOS)
import HeronAvatar
import HeronText
import SwiftUI

@MainActor
public struct PracticeRoomView<Stage: View>: View {
    @Bindable private var store: PracticeStore
    @Environment(\.scenePhase) private var phase
    private let portrait: @MainActor (AgentLook) -> Image?
    private let stage: (PracticePerson) -> Stage

    public init(store: PracticeStore,
                portrait: @escaping @MainActor (AgentLook) -> Image? = { _ in nil },
                @ViewBuilder stage: @escaping (PracticePerson) -> Stage) {
        self.store = store
        self.portrait = portrait
        self.stage = stage
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if store.isTestingWords {
                    Label("Checking your words", systemImage: "mic.fill").font(HeronText.headline)
                    Text(store.hearing.isEmpty ? "Say a name or phrase." : store.hearing)
                        .privacySensitive()
                    Button(words: "Stop listening") { store.finishCheck() }
                } else if store.isActive {
                    PracticeConversation(store: store, stage: stage)
                } else if let practice = store.shown {
                    PracticeReview(store: store, practice: practice)
                        .privacySensitive()
                        .id(practice.id)
                } else if store.choosingDraft {
                    draftChooser
                } else {
                    setup
                }
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding()
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !store.isTestingWords && (store.isConnecting || store.isOn) { PracticeControls(store: store) }
        }
        .id(store.practice?.id ?? store.shown?.id ?? "setup")
        .task(id: phase == .active ? store.shortcutRequest : nil) {
            if store.shortcutRequest != nil {
                if phase == .active { await store.revealShortcut() }
            } else if !store.choosingDraft && store.room.kinds.isEmpty && !store.isLoading {
                await store.load()
            }
        }
    }

    @ViewBuilder private var draftChooser: some View {
        Button { store.close() } label: { Label("All practices", systemImage: "chevron.left").nativeWords() }
        Text("Open an unfinished practice").font(HeronText.title2.bold()).accessibilityAddTraits(.isHeader)
        if store.isReadOnly {
            Text("The microphone stays off. You can read saved practices on this phone.").foregroundStyle(.secondary)
        } else {
            Text("The microphone stays off. Choose a draft and pin it to change which draft the shortcut opens on this device.")
                .foregroundStyle(.secondary)
        }
        if let note = store.note { Text(note).foregroundStyle(.secondary) }
        if store.isLoading || store.shortcutRequest != nil {
            ProgressView("Checking your drafts…")
        } else {
            PracticeHistory(store: store, unfinishedOnly: true).privacySensitive()
        }
    }

    @ViewBuilder private var setup: some View {
        #if os(macOS)
        PracticeDrillsButton(store: store)
        #endif
        if let note = store.note {
            Text(note).foregroundStyle(.secondary).textSelection(.enabled)
        }
        if store.room.kinds.isEmpty {
            if store.isLoading {
                ProgressView("Loading the practice room…")
            } else {
                Button(words: "Reload practice room") { Task { await store.load() } }
            }
        } else {
            if store.isReadOnly {
                Label("This phone can only view saved practices. Use your Mac to make changes.", systemImage: "eye")
                    .foregroundStyle(.secondary)
            } else {
                PracticeChoices(store: store, portrait: portrait, stage: stage)
            }
            Divider()
            PracticeHistory(store: store)
        }
    }
}

@MainActor
private struct PracticeChoices<Stage: View>: View {
    @Bindable var store: PracticeStore
    let portrait: @MainActor (AgentLook) -> Image?
    let stage: (PracticePerson) -> Stage

    var body: some View {
        ViewThatFits(in: .horizontal) {
            scenarios.pickerStyle(.segmented).labelsHidden().fixedSize()
            scenarios.pickerStyle(.menu)
        }
        if store.canPrepareMeeting { MeetingPrepButton(store: store) }
        if let kind = store.kind {
            VStack(alignment: .leading, spacing: 6) {
                Text(kind.ask).font(HeronText.headline)
                TextField("Describe the situation", text: $store.about, axis: .vertical)
                    .lineLimit(2...8).textFieldStyle(.roundedBorder)
                    .accessibilityLabel(kind.ask)
                if store.about.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count > 4_000 {
                    Text("Keep the topic to 4,000 characters or fewer.").foregroundStyle(.red)
                } else {
                    Text(kind.example).font(HeronText.callout).foregroundStyle(.secondary)
                }
            }
        }
        if let person = store.person {
            stage(person).practiceStage(for: person)
        }
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), alignment: .top)], alignment: .leading, spacing: 8) {
            ForEach(store.room.people) { person in
                character(person)
            }
        }
        Stepper("\(store.minutes) minutes", value: $store.minutes, in: 3...30)
            .fixedSize(horizontal: false, vertical: true)
        Text("Your AI provider receives the topic and the words you practice. The last 100 conversations are saved on your Mac. Audio isn’t saved. The characters can’t use tools.")
            .font(HeronText.callout).foregroundStyle(.secondary)
        if store.acceptsVocabulary { VocabularyView(store: store) }
        PracticeModes(store: store, resuming: false) { mode in await store.start(mode) }
            .disabled(!store.canStart)
    }

    private var scenarios: some View {
        HPicker("What to practice", selection: $store.kindID) {
            ForEach(store.room.kinds) { Text($0.title).tag($0.id) }
        }
    }

    private func character(_ person: PracticePerson) -> some View {
        let chosen = person.id == store.personID
        return Button {
            store.personID = person.id
        } label: {
            HStack(spacing: 10) {
                Group {
                    if let image = portrait(person.look) {
                        image.resizable().interpolation(.high).scaledToFill()
                    } else if AvatarPicture.canDraw {
                        AvatarStill(look: person.look, pixels: 96)
                    }
                }
                .frame(width: 48, height: 48)
                .clipShape(Circle())
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(person.name).font(HeronText.headline)
                    Text(person.manner).font(HeronText.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if chosen { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor) }
            }
            .multilineTextAlignment(.leading)
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
            .background(chosen ? Color.accentColor.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(chosen ? Color.accentColor : .secondary.opacity(0.3)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(person.name), \(person.manner)")
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

extension View {
    func practiceStage(for person: PracticePerson) -> some View {
        frame(maxWidth: .infinity).frame(height: 214)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(person.name), \(person.manner)")
    }
}

@MainActor
struct PracticeModes: View {
    @Bindable var store: PracticeStore
    let resuming: Bool
    let begin: (PracticeMode) async -> Void

    var body: some View {
        if store.acceptsVocabulary {
            Toggle("Measure my speaking pace", isOn: $store.reportPace)
            Text("Uses timing from on-device speech recognition. Only the latest rehearsal stays in memory. Turn this off to clear it.")
                .font(HeronText.footnote).foregroundStyle(.secondary)
            if store.reportPace {
                Text("You can pause for up to six seconds between phrases. Tap to finish your answer sooner.")
                    .font(HeronText.footnote).foregroundStyle(.secondary)
            }
        }
        Toggle("Review voice answers before sending", isOn: $store.reviewBeforeSending)
        if store.reviewBeforeSending {
            Text("After each answer, the microphone mutes. Edit the words, send or discard them, then unmute when you’re ready.")
                .font(HeronText.callout).foregroundStyle(.secondary)
        }
        ViewThatFits(in: .horizontal) {
            HStack { choices }.fixedSize()
            VStack(alignment: .leading) { choices }
        }
        .controlSize(.large)
    }

    @ViewBuilder private var choices: some View {
        Button { Task { await begin(.text) } } label: {
            Label(resuming ? "Resume in text" : "Use text", systemImage: "text.bubble").nativeWords()
        }
        .buttonStyle(.borderedProminent)
        Button { Task { await begin(.voice) } } label: {
            Label(resuming ? "Resume by voice" : "Use voice", systemImage: "mic").nativeWords()
        }
        .buttonStyle(.bordered)
    }
}

@MainActor
private struct PracticeHistory: View {
    let store: PracticeStore
    var unfinishedOnly = false

    private var items: [PracticeSummary] { unfinishedOnly ? store.drafts : store.room.practices }

    var body: some View {
        HStack {
            Text(unfinishedOnly ? "Unfinished practices" : "Past practices").font(HeronText.headline).accessibilityAddTraits(.isHeader)
            Spacer()
            Button { Task { await store.load() } } label: {
                Label("Refresh practices", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
            }
            .disabled(store.isLoading)
        }
        if let unavailable = store.room.unavailable, unavailable > 0 {
            Text("Couldn’t open \(unavailable) saved practices. Check the Mac and refresh.")
                .foregroundStyle(.secondary)
        }
        if items.isEmpty {
            Text(unfinishedOnly ? "No unfinished practices available." : "When you’ve answered, you can return here to read the conversation and your feedback.")
                .foregroundStyle(.secondary)
        }
        LazyVStack(alignment: .leading, spacing: 12) {
            ForEach(items) { item in
                Button { Task { await store.open(item.id, unfinishedOnly: unfinishedOnly) } } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(store.title(ofKind: item.kind)) with \(store.person(item.person)?.name ?? "a character")")
                                .font(HeronText.headline)
                            Text(item.headline ?? item.about).lineLimit(2)
                            Text("\(Date(timeIntervalSince1970: TimeInterval(item.startedAt)).formatted(date: .abbreviated, time: .shortened)) · \(status(item))")
                                .font(HeronText.footnote).foregroundStyle(.secondary)
                        }
                        .multilineTextAlignment(.leading)
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Divider()
            }
        }
    }

    private func status(_ item: PracticeSummary) -> String {
        if item.hasFeedback { return "Feedback ready" }
        return item.endedAt == nil ? "In progress" : "Awaiting feedback"
    }
}
#endif
