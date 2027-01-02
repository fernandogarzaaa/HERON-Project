import SwiftUI
import HeronCore
import HeronText

/// The open page inside its place: a title with its pages side by side, or the way back to where it was opened from.
struct DestinationView: View {
    @Bindable var model: AppModel

    private var page: Destination { model.selection }

    var body: some View {
        // A button that names no style of its own looks like the others.
        place.buttonStyle(HButtonStyle(.secondary))
    }

    @ViewBuilder private var place: some View {
        switch page.place {
        case .settings: SettingsPage(model: model)
        case .chat: ChatPlace(model: model)
        default:
            VStack(spacing: 0) {
                if let parent = page.parent, page != .practice || !model.practice.isActive {
                    BackBar(title: page.title, back: parent.title) { model.goBack() }
                } else if !page.place.segments.isEmpty || page == .office, !coversItsPlace {
                    PlaceHeader(model: model, title: page.place.title, segments: page.place.segments) { PlaceActions(model: model, page: page) }
                }
                PageView(model: model, page: page)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .modifier(Arriving()).id(page)
            }
        }
    }

    /// An open project or document has a header of its own, with the way back.
    private var coversItsPlace: Bool {
        (page == .projects && model.projects.openID != nil) || (page == .artifacts && model.artifacts.opened != nil)
    }
}

/// One page, without what stands around it.
struct PageView: View {
    @Bindable var model: AppModel
    let page: Destination

    var body: some View {
        switch page {
        case .today: HomeView(model: model)
        case .chat: ChatView(model: model)
        case .projects: ProjectsView(model: model)
        case .artifacts: ArtifactsView(model: model)
        case .inbox: InboxView(model: model)
        case .memory: MemoryView(model: model)
        case .tasks: TasksView(model: model)
        case .schedules: SchedulesView(model: model)
        case .followUps: FollowUpsView(model: model)
        case .bills: BillsView(model: model)
        case .activity: ActivityView(model: model)
        case .agents: AgentsView(model: model)
        case .office: OfficeView(model: model)
        case .sessions: InheritView(model: model)
        case .shown: ShowView(model: model)
        case .jobs: JobsView(model: model)
        case .runs: RunsView(model: model)
        case .evolution: EvolutionView(model: model)
        case .debugger: DebuggerView(model: model)
        case .calls: CallsView(model: model)
        case .practice:
            if !model.practice.isActive { PracticeView(model: model) }
        case .passwords: PasswordsView(model: model)
        case .plugins: PluginsView(model: model)
        case .settings: SettingsTabContent(model: model, tab: model.settingsTab)
        }
    }
}

/// A page fades in and settles as it opens. Under Reduce Motion it only fades.
struct Arriving: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.heronSnapshotMode) private var snapshotMode
    @State private var arrived = false

    func body(content: Content) -> some View {
        let shown = arrived || snapshotMode
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 8)
            .onAppear { withAnimation(Motion.animation(Motion.settle, reduceMotion: reduceMotion)) { arrived = true } }
    }
}

// MARK: Headers

/// The name of a place, its pages as segments, and the one thing people start there.
struct PlaceHeader<Actions: View>: View {
    @Bindable var model: AppModel
    let title: String
    let segments: [Destination]
    @ViewBuilder var actions: Actions
    @Environment(\.heronTheme) private var theme

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Spacing.s4) { name; pages; Spacer(minLength: Spacing.s3); actions }
            VStack(alignment: .leading, spacing: Spacing.s2) {
                HStack { name; Spacer(minLength: Spacing.s3); actions }
                pages
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Spacing.s6).padding(.top, Spacing.s4).padding(.bottom, Spacing.s1)
    }

    private var name: some View { Text(title).font(HeronFont.title2).foregroundStyle(theme.ink).lineLimit(1).accessibilityAddTraits(.isHeader) }

    @ViewBuilder private var pages: some View {
        if !segments.isEmpty { bar }
    }

    private var bar: some View {
        HSegmentBar(options: segments, title: \.segmentTitle, isOn: { $0 == model.selection }, pick: { model.go($0) })
    }
}

/// The name of a page that was opened from another one, and the way back there.
struct BackBar: View {
    let title: String
    let back: String
    let action: () -> Void
    @Environment(\.heronTheme) private var theme

    var body: some View {
        HStack(spacing: Spacing.s3) {
            Button(action: action) { Label(back, systemImage: "chevron.left") }
                .buttonStyle(HButtonStyle(.link)).fixedSize()
                .keyboardShortcut("[", modifiers: .command)
                .help("Back to \(back) (⌘[)")
                .accessibilityLabel("Back to \(back)")
            Text(title).font(HeronFont.title2).foregroundStyle(theme.ink).lineLimit(1).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Spacing.s6).padding(.top, Spacing.s4).padding(.bottom, Spacing.s2)
    }
}

/// A few choices side by side, in the type of the app, so it grows with the text size. The mark slides to the one that is on.
struct HSegmentBar<Option: Hashable>: View {
    let options: [Option]
    let title: (Option) -> String
    let isOn: (Option) -> Bool
    let pick: (Option) -> Void
    var vertical = false
    @Environment(\.heronTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var mark

    var body: some View {
        let row = vertical ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(spacing: 2))
        row {
            ForEach(options, id: \.self) { option in
                let on = isOn(option)
                Button { pick(option) } label: {
                    Text(title(option)).font(HeronFont.body.weight(on ? .medium : .regular)).foregroundStyle(on ? theme.ink : theme.ink2)
                        .lineLimit(1).fixedSize()
                        .padding(.horizontal, Spacing.s3).padding(.vertical, 4)
                        .background {
                            if on {
                                RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(theme.surface)
                                    .shadow(color: .black.opacity(theme.isDark ? 0.3 : 0.1), radius: 1, y: 0.5)
                                    .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).stroke(theme.cardBorder, lineWidth: theme.cardBorderWidth))
                                    .matchedGeometryEffect(id: "mark", in: mark)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: Radius.control + 2, style: .continuous).fill(theme.raised))
        .animation(Motion.animation(Motion.settle, reduceMotion: reduceMotion), value: options.first(where: isOn))
        .accessibilityElement(children: .contain)
    }
}

/// Choices side by side on every page, drawn as the switch in a place's header. Inside this app it stands in for the shared
/// `HSegments`, which the iPhone keeps.
struct HSegments<Value: Hashable>: View {
    private let title: String
    @Binding private var selection: Value
    private let values: [Value]
    private let showsTitle: Bool
    private let name: (Value) -> String
    @Environment(\.isEnabled) private var enabled

    init(_ title: String, selection: Binding<Value>, _ values: [Value], showsTitle: Bool = false, name: @escaping (Value) -> String) {
        self.title = title
        _selection = selection
        self.values = values
        self.showsTitle = showsTitle
        self.name = name
    }

    var body: some View {
        HStack(spacing: Spacing.s2) {
            if showsTitle { Text(title).font(HeronFont.body).accessibilityHidden(true) }
            // Below each other where the words don't fit beside each other.
            ViewThatFits(in: .horizontal) { bar(vertical: false); bar(vertical: true) }
        }
        .opacity(enabled ? 1 : 0.5)
        .accessibilityElement(children: .contain).accessibilityLabel(title)
    }

    private func bar(vertical: Bool) -> some View {
        HSegmentBar(options: values, title: name, isOn: { $0 == selection }, pick: { selection = $0 }, vertical: vertical)
    }
}

/// What a place's header offers on the right.
private struct PlaceActions: View {
    @Bindable var model: AppModel
    let page: Destination

    var body: some View {
        switch page {
        case .projects:
            HStack(spacing: Spacing.s2) {
                ProjectFindingMenu(model: model)
                Button { model.projects.isCreating = true } label: { Label("New project", systemImage: "plus") }.buttonStyle(HButtonStyle(.primary))
            }
        case .artifacts: Button { model.newConversation() } label: { Label("Ask for something", systemImage: "plus") }.buttonStyle(HButtonStyle(.primary))
        case .agents: Button { model.desk.sheet = .add } label: { Label("New agent", systemImage: "plus") }.buttonStyle(HButtonStyle(.primary))
        case .jobs: NewJobMenu(model: model)
        // The two rooms next door, calls with other people and rehearsals, and the way to change this one.
        case .office:
            ViewThatFits(in: .horizontal) {
                rooms.labelStyle(.titleAndIcon)
                rooms.labelStyle(.iconOnly)
            }
        default: EmptyView()
        }
    }
}

private extension PlaceActions {
    var rooms: some View {
        HStack(spacing: Spacing.s2) {
            Button { model.go(.calls) } label: { Label("Meeting room", systemImage: Destination.calls.symbol).lineLimit(1) }
                .help("Meeting room: send an agent to a Meet, Teams or Zoom call")
            Button { model.go(.practice) } label: { Label("Practice room", systemImage: Destination.practice.symbol).lineLimit(1) }
                .help("Practice room: rehearse an interview, a pitch or a hard talk")
            if model.office.room.plan != nil {
                Button { model.office.edit() } label: { Label("Edit team room", systemImage: "square.and.pencil").lineLimit(1) }
                    .help("Edit team room").disabled(model.office.room.isEditing)
            }
        }
        .buttonStyle(HButtonStyle(.secondary)).fixedSize()
    }
}

/// The three ways to give Heron a job: at a set time, by showing it once, or from a file.
private struct NewJobMenu: View {
    @Bindable var model: AppModel

    var body: some View {
        Menu {
            Button { model.newSchedule() } label: { Label("Run something on a schedule", systemImage: "clock") }
            Button { model.go(.shown) } label: { Label("Show \(model.agentName) a task", systemImage: "hand.point.up.left") }
            Button { model.jobs.choosesFile = true } label: { Label("Open a job from a file…", systemImage: "doc") }
        } label: { Label("New job", systemImage: "plus") }
            .menuStyle(.button).buttonStyle(HButtonStyle(.primary)).menuIndicator(.hidden).fixedSize()
    }
}

// MARK: Chat

/// Chat with its history beside it, or the sessions of other coding tools.
struct ChatPlace: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @State private var width: CGFloat = 900
    @State private var showsHistory = false

    private var column: CGFloat { HeronText.room(232) }
    /// With a small window and large words the chat keeps the room, and the history opens from a button.
    private var fits: Bool { width - column >= 440 }

    var body: some View {
        Group {
            if model.selection == .sessions {
                VStack(spacing: 0) {
                    PlaceHeader(model: model, title: Place.chat.title, segments: Place.chat.segments) { EmptyView() }
                    PageView(model: model, page: .sessions).frame(maxWidth: .infinity, maxHeight: .infinity).modifier(Arriving())
                }
            } else {
                HStack(spacing: 0) {
                    if fits {
                        ChatHistory(model: model).frame(width: column)
                        Rectangle().fill(theme.hairline).frame(width: 1)
                    }
                    VStack(spacing: 0) {
                        if !fits {
                            HStack {
                                Button { showsHistory = true } label: { Label("All chats", systemImage: "sidebar.left") }.buttonStyle(HButtonStyle(.link))
                                    .popover(isPresented: $showsHistory, arrowEdge: .bottom) { ChatHistory(model: model).frame(width: column + 20, height: 460) }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, Spacing.s4).padding(.top, Spacing.s3)
                        }
                        ChatView(model: model)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity).modifier(Arriving())
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onChange(of: model.chat.currentSessionID) { showsHistory = false }
    }
}
