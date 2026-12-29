#if os(macOS) || os(iOS)
import HeronAvatar
import SwiftUI

@MainActor
public struct PracticeRoomView<Stage: View>: View {
    @Bindable private var store: PracticeStore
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
                if store.isActive {
                    PracticeConversation(store: store, stage: stage)
                } else if let practice = store.shown {
                    PracticeReview(store: store, practice: practice)
                        .id(practice.id)
                } else {
                    setup
                }
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding()
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if store.isConnecting || store.isOn { PracticeControls(store: store) }
        }
        .id(store.practice?.id ?? store.shown?.id ?? "setup")
        .task {
            if store.room.kinds.isEmpty && !store.isLoading { await store.load() }
        }
    }

    @ViewBuilder private var setup: some View {
        if let note = store.note {
            Text(note).foregroundStyle(.secondary).textSelection(.enabled)
        }
        if store.room.kinds.isEmpty {
            if store.isLoading {
                ProgressView("Loading the practice room…")
            } else {
                Button("Reload practice room") { Task { await store.load() } }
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
        if let kind = store.kind {
            VStack(alignment: .leading, spacing: 6) {
                Text(kind.ask).font(.headline)
                TextField("Describe the situation", text: $store.about, axis: .vertical)
                    .lineLimit(2...8).textFieldStyle(.roundedBorder)
                    .accessibilityLabel(kind.ask)
                if store.about.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count > 4_000 {
                    Text("Keep the topic to 4,000 characters or fewer.").foregroundStyle(.red)
                } else {
                    Text(kind.example).font(.callout).foregroundStyle(.secondary)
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
            .font(.callout).foregroundStyle(.secondary)
        PracticeModes(resuming: false) { mode in await store.start(mode) }
            .disabled(!store.canStart)
    }

    private var scenarios: some View {
        Picker("What to practice", selection: $store.kindID) {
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
                    Text(person.name).font(.headline)
                    Text(person.manner).font(.callout).foregroundStyle(.secondary)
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

struct PracticeModes: View {
    let resuming: Bool
    let begin: (PracticeMode) async -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack { choices }.fixedSize()
            VStack(alignment: .leading) { choices }
        }
        .controlSize(.large)
    }

    @ViewBuilder private var choices: some View {
        Button { Task { await begin(.text) } } label: {
            Label(resuming ? "Resume in text" : "Use text", systemImage: "text.bubble")
        }
        .buttonStyle(.borderedProminent)
        Button { Task { await begin(.voice) } } label: {
            Label(resuming ? "Resume by voice" : "Use voice", systemImage: "mic")
        }
        .buttonStyle(.bordered)
    }
}

@MainActor
private struct PracticeHistory: View {
    let store: PracticeStore

    var body: some View {
        HStack {
            Text("Past practices").font(.headline).accessibilityAddTraits(.isHeader)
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
        if store.room.practices.isEmpty {
            Text("When you’ve answered, you can return here to read the conversation and your feedback.")
                .foregroundStyle(.secondary)
        }
        LazyVStack(alignment: .leading, spacing: 12) {
            ForEach(store.room.practices) { item in
                Button { Task { await store.open(item.id) } } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(store.title(ofKind: item.kind)) with \(store.person(item.person)?.name ?? "a character")")
                                .font(.headline)
                            Text(item.headline ?? item.about).lineLimit(2)
                            Text("\(Date(timeIntervalSince1970: TimeInterval(item.startedAt)).formatted(date: .abbreviated, time: .shortened)) · \(status(item))")
                                .font(.footnote).foregroundStyle(.secondary)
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
