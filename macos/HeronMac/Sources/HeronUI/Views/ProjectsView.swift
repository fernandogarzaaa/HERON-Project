import SwiftUI
import AppKit
import HeronAvatar
import HeronCore

/// Projects: everything that belongs together in one place. The cards, or the one that is open.
struct ProjectsView: View {
    @Bindable var model: AppModel
    @State private var creating = false
    @State private var showsArchived = false
    @Environment(\.heronTheme) private var theme

    private var store: ProjectsStore { model.projects }

    var body: some View {
        Group {
            if let page = store.page {
                ProjectPageView(model: model, page: page).id(page.project.id)
            } else if store.openID != nil {
                if let problem = store.error {
                    EmptyStateView(title: "Couldn't open this project", text: problem, actionTitle: "Back to projects") { model.go(.projects) }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    SkeletonRows().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
            } else {
                list
            }
        }
        .sheet(isPresented: $creating) { NewProjectSheet(model: model) { creating = false } }
    }

    private var list: some View {
        ScreenScaffold(loading: store.loadState.isLoading, failure: store.loadState.failureText, isEmpty: store.finding == nil, empty: EmptyView()) {
            VStack(alignment: .leading, spacing: Spacing.s5) {
                HStack(spacing: Spacing.s2) {
                    Text("Projects").font(HeronFont.title2).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
                    Spacer()
                    options
                    Button { creating = true } label: { Label("New project", systemImage: "plus") }.buttonStyle(HButtonStyle(.primary))
                }
                notices
                if store.active.isEmpty {
                    EmptyStateView(title: "Keep what belongs together in one place",
                                   text: "A project holds its chats, what was made in them, and what \(model.agentName) should keep in mind.",
                                   actionTitle: "New project") { creating = true }
                        .frame(maxWidth: .infinity).padding(.vertical, Spacing.s8)
                } else {
                    cards(store.active)
                }
                if !store.archived.isEmpty {
                    Button { showsArchived.toggle() } label: {
                        Label("Archived projects (\(store.archived.count))", systemImage: showsArchived ? "chevron.down" : "chevron.right")
                    }
                    .buttonStyle(HButtonStyle(.link))
                    if showsArchived { cards(store.archived) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func cards(_ rows: [ProjectRow]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: Spacing.s4, alignment: .top)], alignment: .leading, spacing: Spacing.s4) {
            ForEach(rows) { ProjectCard(model: model, row: $0) }
        }
    }

    /// Only for an owner who lets Heron look at other AI tools. The others are offered that in the notices.
    @ViewBuilder private var options: some View {
        if let finding = store.finding, finding.allowed {
            Menu {
                Toggle("Make projects from my AI sessions", isOn: Binding(get: { finding.on }, set: { on in Task { await store.setFinding(on: on) } }))
                Toggle("Let \(model.agentName)'s AI name and match them", isOn: Binding(get: { finding.ai }, set: { on in Task { await store.setAI(on) } })).disabled(!finding.on)
            } label: { Image(systemName: "ellipsis").frame(width: 16, height: 16) }
                .menuStyle(.button).buttonStyle(HButtonStyle(.secondary)).menuIndicator(.hidden).fixedSize().disabled(store.busy).help("How projects are found").accessibilityLabel("How projects are found")
        }
    }

    // MARK: What Heron found

    @ViewBuilder private var notices: some View {
        if let problem = store.error ?? store.finding?.problem {
            Text(problem).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        if store.isSorting {
            HStack(spacing: Spacing.s2) {
                ProgressView().controlSize(.small)
                Text("Naming and matching your projects").foregroundStyle(theme.ink2)
            }
        }
        // One card for everything Heron asks here, so the projects stay in view.
        if let finding = store.finding, !finding.allowed || store.offersAI || !finding.asks.isEmpty {
            RowGroup {
                if !finding.allowed {
                    notice("Work in Claude Code, Codex and other AI tools can show up here too. \(model.agentName) makes a project for each folder or repository.") {
                        Button("Turn it on in AI sessions") { model.go(.sessions) }
                    }
                } else if store.offersAI {
                    notice("\(model.agentName)'s AI can name these projects and match the ones that belong together. It reads folder names and session titles.") {
                        Button("Not now") { store.hideOffer() }
                        Button("Let it sort them") { Task { await store.setAI(true) } }.disabled(store.busy)
                    }
                }
                ForEach(finding.asks) { ask in
                    if ask.id != finding.asks.first?.id || !finding.allowed || store.offersAI { RowDivider() }
                    notice(Self.question(ask)) {
                        Button("No") { Task { await store.answer(ask, yes: false) } }
                        Button("Yes") { Task { await store.answer(ask, yes: true) } }
                    }
                    .disabled(store.busy)
                }
            }
        }
    }

    static func question(_ ask: ProjectQuestion) -> String {
        ask.kind == "join" ? "Are “\(ask.one)” and “\(ask.project)” the same project?" : "Does the \(ask.tool ?? "AI") session “\(ask.one)” belong to “\(ask.project)”?"
    }

    private func notice<Actions: View>(_ text: String, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: Spacing.s3) {
            Text(text).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Spacing.s3)
            actions().buttonStyle(HButtonStyle(.secondary)).fixedSize()
        }
        .padding(.horizontal, Spacing.s4).padding(.vertical, Spacing.s2)
    }
}

/// An agent's face, or its first letter where faces can't be drawn.
struct ProjectFace: View {
    let model: AppModel
    let agent: ProjectAgent
    var size: CGFloat = 32
    @Environment(\.heronTheme) private var theme

    var body: some View {
        if AvatarPicture.canDraw, let look = model.looks.look(of: agent.id) {
            AgentPortrait(look: look, size: size)
        } else {
            Text(agent.name.prefix(1).uppercased()).font(HeronFont.subLabel).foregroundStyle(theme.ink2)
                .frame(width: size, height: size).background(Circle().fill(theme.raised)).overlay(Circle().stroke(theme.hairline, lineWidth: 1))
                .accessibilityHidden(true)
        }
    }
}

/// A dot and a few words: how a project or a chat stands.
struct StandingLine: View {
    let standing: ProjectStanding?
    var isNew = false
    let text: String
    @Environment(\.heronTheme) private var theme

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(dot).frame(width: 7, height: 7).accessibilityHidden(true)
            Text(text).font(strong ? HeronFont.subLabel : HeronFont.sub).foregroundStyle(ink).lineLimit(1)
        }
    }

    private var strong: Bool { standing == .waiting || standing == .working || isNew }
    private var dot: Color {
        switch standing {
        case .waiting: theme.waitingMark
        case .working: theme.accent
        default: isNew ? theme.ok : theme.ink3.opacity(0.5)
        }
    }
    private var ink: Color {
        switch standing {
        case .waiting: theme.waiting
        case .working: theme.ink
        default: isNew ? theme.ok : theme.ink3
        }
    }
}

private struct ProjectCard: View {
    @Bindable var model: AppModel
    let row: ProjectRow
    @State private var hovering = false
    @Environment(\.heronTheme) private var theme

    private var store: ProjectsStore { model.projects }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Radius.card, style: .continuous) }

    var body: some View {
        Button { Task { await model.openProject(row.id) } } label: { content }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .overlay(alignment: .topTrailing) { if row.found?.made == true && !row.project.archived { remove } }
            .contextMenu {
                Button(row.project.archived ? "Restore" : "Archive") { Task { await store.save(row.project, archived: !row.project.archived) } }.disabled(store.busy)
            }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text(row.project.name).font(HeronFont.title3).foregroundStyle(theme.ink).lineLimit(1).padding(.trailing, row.found?.made == true ? 28 : 0)
            // Always two lines high, so the cards of a row line up.
            Text(row.purpose.isEmpty ? " " : row.purpose).foregroundStyle(theme.ink2).lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
            StandingLine(standing: row.standing, isNew: store.hasNews(row), text: store.state(of: row))
            Rectangle().fill(theme.hairline).frame(height: 1).padding(.top, Spacing.s1)
            HStack(spacing: Spacing.s2) {
                if row.agents.isEmpty, let found = row.found {
                    Label(found.tools.isEmpty ? "From your AI tools" : found.tools.prefix(2).joined(separator: ", "), systemImage: "sparkle.magnifyingglass").lineLimit(1)
                } else {
                    HStack(spacing: -6) { ForEach(row.agents.prefix(4)) { ProjectFace(model: model, agent: $0, size: 24) } }
                        .accessibilityElement(children: .ignore).accessibilityLabel(row.agents.map(\.name).joined(separator: ", "))
                }
                Spacer(minLength: Spacing.s2)
                Text(ProjectsStore.counts(row)).lineLimit(1).layoutPriority(1)
            }
            .font(HeronFont.sub).foregroundStyle(theme.ink3).frame(height: 26)
        }
        .padding(Spacing.s4)
        .background(shape.fill(hovering ? theme.raised : theme.surface))
        .overlay(shape.stroke(row.standing == .waiting ? theme.waitingMark : theme.cardBorder, lineWidth: theme.cardBorderWidth))
        .contentShape(shape)
    }

    private var remove: some View {
        Button { Task { await store.save(row.project, archived: true) } } label: {
            Image(systemName: "xmark").foregroundStyle(theme.ink3).frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain).padding(Spacing.s2).disabled(store.busy)
        .help("\(model.agentName) found this project. Remove it: your sessions stay as they are, and it moves to Archived projects.")
        .accessibilityLabel("Remove \(row.project.name)")
    }
}

// MARK: One project

private struct ProjectPageView: View {
    @Bindable var model: AppModel
    let page: ProjectPage
    @State private var words = ""
    @State private var agentID = NamedAgent.defaultID
    @State private var sheet: PageSheet?
    @State private var showsAllMade = false
    @State private var showsAllSessions = false
    @Environment(\.heronTheme) private var theme

    private enum PageSheet: String, Identifiable { case chats, note, edit; var id: String { rawValue } }
    private static let short = 4, shortSessions = 6

    private var store: ProjectsStore { model.projects }
    private var project: ProjectInfo { page.project }

    var body: some View {
        HScroll {
            VStack(alignment: .leading, spacing: Spacing.s5) {
                top
                if let problem = store.error ?? page.found?.problem {
                    Text(problem).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                if project.archived { archivedNote } else { startBox }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: Spacing.s6) {
                        work.frame(minWidth: 380, idealWidth: 420, maxWidth: .infinity)
                        kept.frame(width: 290)
                    }
                    VStack(alignment: .leading, spacing: Spacing.s5) { work; kept }
                }
            }
            .frame(maxWidth: 1080, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, Spacing.s6).padding(.top, Spacing.s5).padding(.bottom, Spacing.s8)
        }
        .sheet(item: $sheet) { which in
            switch which {
            case .chats: AddChatsSheet(model: model, project: project, inIt: Set(page.chats.map(\.id))) { sheet = nil }
            case .note: NoteSheet(store: store, project: project.id) { sheet = nil }
            case .edit: EditProjectSheet(store: store, project: project) { sheet = nil }
            }
        }
    }

    private var top: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            Button { store.close(); Task { await store.refresh() } } label: { Label("Projects", systemImage: "chevron.left") }.buttonStyle(HButtonStyle(.link))
            HStack(alignment: .top, spacing: Spacing.s2) {
                VStack(alignment: .leading, spacing: Spacing.s1) {
                    Text(project.name).font(HeronFont.title2).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                    let purpose = project.summary.isEmpty ? page.found?.about ?? "" : project.summary
                    if !purpose.isEmpty { Text(purpose).foregroundStyle(theme.ink2).lineLimit(3).fixedSize(horizontal: false, vertical: true) }
                }
                Spacer(minLength: Spacing.s3)
                together
                more
            }
        }
    }

    @ViewBuilder private var together: some View {
        if let id = page.together?.artifactId {
            Button("All on one page") { Task { await model.openArtifact(id, from: project) } }.buttonStyle(HButtonStyle(.secondary)).fixedSize()
                .help("The page that puts this project together")
        } else if !project.archived {
            Button("Put it together") { Task { await model.putTogether(project.id) } }.buttonStyle(HButtonStyle(.secondary)).fixedSize()
                .disabled(store.busy || (page.chats.isEmpty && (page.found?.sessions.isEmpty ?? true)))
                .help("One page from everything in the project: in short, done, decided and still open")
        }
    }

    private var more: some View {
        Menu {
            Button("Change name or purpose…") { sheet = .edit }
            if let found = page.found, found.places.count > 1 {
                Menu("Make a folder its own project") {
                    ForEach(Array(found.places.enumerated()), id: \.offset) { at, name in
                        Button(name) { Task { await store.separate(at, of: project.id) } }
                    }
                }
            }
            Divider()
            Button(project.archived ? "Restore" : "Archive") {
                Task { if await store.save(project, archived: !project.archived), !project.archived { store.close() } }
            }
        } label: { Image(systemName: "ellipsis").frame(width: 16, height: 16) }
            .menuStyle(.button).buttonStyle(HButtonStyle(.secondary)).menuIndicator(.hidden).fixedSize().disabled(store.busy).help("More").accessibilityLabel("More")
    }

    private var archivedNote: some View {
        HStack {
            Text("This project is archived. Its chats and results are still here.").foregroundStyle(theme.ink2)
            Spacer()
            Button("Restore") { Task { await store.save(project, archived: false) } }.buttonStyle(HButtonStyle(.secondary)).disabled(store.busy)
        }
    }

    // MARK: Start something

    private var agents: [NamedAgent] { model.agents.agents.filter { !$0.isDefault } }
    private var agent: NamedAgent? { agents.first { $0.id == agentID } }
    private var canStart: Bool { !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var startBox: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            TextField("What should happen next?", text: $words, axis: .vertical).textFieldStyle(.plain).lineLimit(1...6).onSubmit(start)
                .accessibilityLabel("What should happen next?")
            HStack(spacing: Spacing.s3) {
                if !agents.isEmpty {
                    Picker("Who does it", selection: $agentID) {
                        Text("\(model.agentName) picks who").tag(NamedAgent.defaultID)
                        ForEach(agents) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden().fixedSize()
                }
                Text("Starts a new chat in this project").font(HeronFont.sub).foregroundStyle(theme.ink3)
                Spacer()
                Button("Start", action: start).buttonStyle(HButtonStyle(.primary)).disabled(!canStart)
            }
        }
        .padding(Spacing.s4)
        .background(RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous).fill(theme.surface))
        .overlay(RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous).stroke(theme.cardBorder, lineWidth: theme.cardBorderWidth))
    }

    private func start() {
        guard canStart else { return }
        let (asked, who) = (words, agent)
        words = ""
        Task { await model.start(asked, in: project.id, with: who) }
    }

    // MARK: Left: what needs the owner, the chats, the other tools

    private var work: some View {
        VStack(alignment: .leading, spacing: Spacing.s5) {
            if !page.waiting.isEmpty {
                section("Needs you") { ForEach(page.waiting) { needs($0) } }
            }
            section("Chats") {
                if page.chats.isEmpty {
                    Text("No chats yet. Start one above, or add one you already have.").foregroundStyle(theme.ink3).fixedSize(horizontal: false, vertical: true)
                } else {
                    RowGroup {
                        ForEach(page.chats) { chat in
                            if chat.id != page.chats.first?.id { RowDivider() }
                            chatRow(chat)
                        }
                    }
                }
                if !project.archived { add("Add a chat you already have") { sheet = .chats } }
            }
            if let found = page.found, !found.sessions.isEmpty {
                section("In your other AI tools") {
                    let shown = showsAllSessions ? found.sessions : Array(found.sessions.prefix(Self.shortSessions))
                    RowGroup {
                        ForEach(shown) { one in
                            if one.id != shown.first?.id { RowDivider() }
                            sessionRow(one)
                        }
                    }
                    if !showsAllSessions, found.sessions.count > Self.shortSessions {
                        Button("Show all \(found.sessions.count)") { showsAllSessions = true }.buttonStyle(HButtonStyle(.link))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            SectionLabel(title)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func add(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: "plus") }.buttonStyle(HButtonStyle(.link)).disabled(store.busy)
    }

    private func needs(_ w: ProjectPage.Waiting) -> some View {
        HStack(spacing: Spacing.s3) {
            ProjectFace(model: model, agent: w.agent, size: 36)
            VStack(alignment: .leading, spacing: Spacing.s1) {
                Text("\(w.agent.name) needs your yes").font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
                Text(w.summary.isEmpty ? w.sessionTitle : w.summary).foregroundStyle(theme.ink2).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                if w.outside { HTag("Outside content", tone: .outside, symbol: "globe") }
            }
            Spacer(minLength: Spacing.s2)
            Button("Review") { Task { await model.review(w) } }.buttonStyle(HButtonStyle(.secondary)).fixedSize()
        }
        .padding(Spacing.s3)
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(theme.surface))
        .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).stroke(theme.waitingMark, lineWidth: theme.cardBorderWidth))
    }

    private static func words(_ standing: ProjectStanding) -> String {
        switch standing {
        case .waiting: "Waiting for your yes"
        case .working: "Working now"
        case .stopped: "Stopped before it was done"
        case .finished: "Finished"
        }
    }

    private func chatRow(_ c: ProjectPage.Chat) -> some View {
        Button { Task { await model.openConversation(c.id) } } label: {
            HStack(spacing: Spacing.s3) {
                ProjectFace(model: model, agent: c.agent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.title.isEmpty ? "New conversation" : c.title).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink).lineLimit(1)
                    StandingLine(standing: c.standing, text: c.archived ? "Archived" : Self.words(c.standing))
                }
                Spacer(minLength: Spacing.s2)
                if c.outside { Image(systemName: "globe").foregroundStyle(theme.outside).help("It has read outside content").accessibilityLabel("Has read outside content") }
                Text(c.standing == .working ? "Now" : Fmt.relative(c.updated)).font(HeronFont.sub).foregroundStyle(theme.ink3)
            }
            .padding(.horizontal, Spacing.s3).padding(.vertical, Spacing.s2).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { Button("Take out of this project") { Task { await store.move([c.id], to: nil) } }.disabled(store.busy || c.standing == .working) }
    }

    private static func words(_ stop: InheritedSession.Stop) -> String {
        switch stop.why {
        case "finished": "Finished"
        case "running": "Working now"
        case "limited": "Stopped at a usage limit"
        case "refused": "Declined by its AI"
        default: "Not finished"
        }
    }

    private func sessionRow(_ one: ProjectPage.Session) -> some View {
        let s = one.session
        return HStack(spacing: Spacing.s3) {
            Image(systemName: "terminal").foregroundStyle(theme.ink3).frame(width: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(s.title.isEmpty ? "Untitled session" : s.title).foregroundStyle(theme.ink).lineLimit(1)
                Text("\(s.tool) · \(one.continuedIn == nil ? Self.words(s.stop) : "Continued here") · \(Fmt.relative(s.changed))").font(HeronFont.sub).foregroundStyle(theme.ink3).lineLimit(1)
            }
            Spacer(minLength: Spacing.s2)
            if let chat = one.continuedIn {
                Button("Open") { Task { await model.openConversation(chat) } }.buttonStyle(HButtonStyle(.link))
            } else if s.canContinue, !project.archived {
                Button("Continue") { Task { await model.continueFound(s) } }.buttonStyle(HButtonStyle(.link)).disabled(model.inherit.busy)
                    .help("Go on with it in \(model.agentName), in this project")
            }
        }
        .padding(.horizontal, Spacing.s3).padding(.vertical, Spacing.s2)
    }

    // MARK: Right: what was made, and what to keep in mind

    private var kept: some View {
        VStack(alignment: .leading, spacing: Spacing.s5) {
            section("Made here") {
                let all = page.results.count + page.files.count
                if all == 0 {
                    Text("Documents, trackers and files from these chats show up here.").foregroundStyle(theme.ink3).fixedSize(horizontal: false, vertical: true)
                } else {
                    let results = showsAllMade ? page.results : Array(page.results.prefix(Self.short))
                    let files = showsAllMade ? page.files : Array(page.files.prefix(max(0, Self.short - results.count)))
                    RowGroup {
                        ForEach(results) { a in
                            if a.id != results.first?.id { RowDivider() }
                            made(a.title, a.kind.title, a.kind.symbol, outside: a.outside, isNew: store.isNew(a)) { Task { await model.openArtifact(a.id, from: project) } }
                        }
                        ForEach(files) { f in
                            if !results.isEmpty || f.id != files.first?.id { RowDivider() }
                            made(f.name, "File on your Mac", "doc", outside: f.outside, isNew: false) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: f.path)]) }
                                .help("Show in Finder: \(f.path)")
                        }
                    }
                    if !showsAllMade, all > results.count + files.count {
                        Button("Show all \(all)") { showsAllMade = true }.buttonStyle(HButtonStyle(.link))
                    }
                }
            }
            section("Keep in mind") {
                if page.notes.isEmpty {
                    Text("What every chat in this project should know.").foregroundStyle(theme.ink3).fixedSize(horizontal: false, vertical: true)
                } else {
                    RowGroup {
                        ForEach(page.notes) { note in
                            if note.id != page.notes.first?.id { RowDivider() }
                            Text(note.content).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                                .padding(Spacing.s3).frame(maxWidth: .infinity, alignment: .leading)
                                .contextMenu { Button("Remove") { Task { await store.deleteNote(note.id, of: project.id) } }.disabled(store.busy) }
                        }
                    }
                }
                if !project.archived { add("Add a note") { sheet = .note } }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func made(_ title: String, _ kind: String, _ symbol: String, outside: Bool, isNew: Bool, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            HStack(spacing: Spacing.s3) {
                Image(systemName: symbol).foregroundStyle(theme.accent).frame(width: 20).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink).lineLimit(1)
                    Text(kind).font(HeronFont.sub).foregroundStyle(theme.ink3)
                }
                Spacer(minLength: Spacing.s2)
                if outside { Image(systemName: "globe").foregroundStyle(theme.outside).help("Uses outside content").accessibilityLabel("Uses outside content") }
                if isNew { Text("New").font(HeronFont.subLabel).foregroundStyle(theme.ok) }
            }
            .padding(.horizontal, Spacing.s3).padding(.vertical, Spacing.s2).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: Sheets

/// The frame of every sheet here: a title, what it holds, and its two buttons.
private struct ProjectSheet<Content: View>: View {
    let title: String
    let action: String
    let canAct: Bool
    let error: String?
    let close: () -> Void
    let act: () -> Void
    @ViewBuilder var content: Content
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            Text(title).font(HeronFont.title2).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
            content
            if let error { Text(error).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
            HStack(spacing: Spacing.s2) {
                Spacer()
                Button("Cancel", action: close).buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
                Button(action, action: act).buttonStyle(HButtonStyle(.primary)).keyboardShortcut(.defaultAction).disabled(!canAct)
            }
        }
        .padding(Spacing.s6).frame(width: 480).background(theme.window)
    }
}

private struct FieldLabel: View {
    let title: String
    var optional = false
    @Environment(\.heronTheme) private var theme
    var body: some View {
        HStack(spacing: Spacing.s1) {
            Text(title).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
            if optional { Text("Optional").font(HeronFont.sub).foregroundStyle(theme.ink3) }
        }
    }
}

private struct ProjectFields: View {
    @Binding var name: String
    @Binding var purpose: String
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            FieldLabel(title: "Name")
            TextField("Open a small café", text: $name).accessibilityLabel("Name")
            FieldLabel(title: "What is it for?", optional: true).padding(.top, Spacing.s2)
            TextField("Find a place, sort the permits and open in June", text: $purpose, axis: .vertical).lineLimit(1...4).accessibilityLabel("What is it for?")
        }
        .textFieldStyle(.roundedBorder)
    }
}

/// The owner's conversations with a box to tick, newest first.
private struct ChatPicker: View {
    let chats: [SessionSummary]
    @Binding var ticked: Set<String>
    var body: some View {
        HScroll(maxHeight: 230) {
            RowGroup {
                ForEach(chats) { s in
                    if s.id != chats.first?.id { RowDivider() }
                    HStack {
                        HCheckbox(isOn: Binding(get: { ticked.contains(s.id) }, set: { if $0 { ticked.insert(s.id) } else { ticked.remove(s.id) } }), label: SidebarView.title(s)).lineLimit(1)
                        Spacer(minLength: Spacing.s2)
                        WhenText(date: s.updatedAt)
                    }
                    .padding(.horizontal, Spacing.s3).padding(.vertical, Spacing.s2)
                }
            }
        }
    }

    private struct WhenText: View {
        let date: Date
        @Environment(\.heronTheme) private var theme
        var body: some View { Text(Fmt.relative(date)).font(HeronFont.sub).foregroundStyle(theme.ink3) }
    }
}

struct NewProjectSheet: View {
    @Bindable var model: AppModel
    let close: () -> Void
    @State private var name = ""
    @State private var purpose = ""
    @State private var ticked: Set<String> = []

    private var chats: [SessionSummary] { model.chat.conversations.filter { !$0.archived && $0.messages > 0 } }

    var body: some View {
        ProjectSheet(title: "New project", action: "Create project", canAct: !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !model.projects.busy,
                     error: model.projects.error, close: close, act: create) {
            ProjectFields(name: $name, purpose: $purpose)
            if !chats.isEmpty {
                FieldLabel(title: "Chats to put in it", optional: true)
                ChatPicker(chats: chats, ticked: $ticked)
            }
        }
    }

    private func create() {
        Task {
            guard let id = await model.projects.create(name: name, purpose: purpose, chats: Array(ticked)) else { return }
            let problem = model.projects.error
            close()
            await model.openProject(id)
            if let problem { model.projects.report(problem) }
        }
    }
}

private struct AddChatsSheet: View {
    @Bindable var model: AppModel
    let project: ProjectInfo
    let inIt: Set<String>
    let close: () -> Void
    @State private var ticked: Set<String> = []
    @Environment(\.heronTheme) private var theme

    private var chats: [SessionSummary] { model.chat.conversations.filter { !$0.archived && $0.messages > 0 && !inIt.contains($0.id) } }

    var body: some View {
        ProjectSheet(title: "Add chats to \(project.name)", action: "Add", canAct: !ticked.isEmpty && !model.projects.busy, error: model.projects.error, close: close,
                     act: { Task { if await model.projects.move(Array(ticked), to: project.id) { close() } } }) {
            if chats.isEmpty {
                Text("Every chat you have is already here.").foregroundStyle(theme.ink2)
            } else {
                Text("A chat is in one project at a time. Adding it here takes it out of any other.").foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                ChatPicker(chats: chats, ticked: $ticked)
            }
        }
    }
}

private struct NoteSheet: View {
    let store: ProjectsStore
    let project: Int
    let close: () -> Void
    @State private var words = ""

    var body: some View {
        ProjectSheet(title: "Keep in mind", action: "Add", canAct: !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !store.busy, error: store.error, close: close,
                     act: { Task { if await store.addNote(words, to: project) { close() } } }) {
            TextField("Rent stays under ₱60,000 a month", text: $words, axis: .vertical).lineLimit(2...6).textFieldStyle(.roundedBorder).accessibilityLabel("Note")
        }
    }
}

private struct EditProjectSheet: View {
    let store: ProjectsStore
    let project: ProjectInfo
    let close: () -> Void
    @State private var name: String
    @State private var purpose: String

    init(store: ProjectsStore, project: ProjectInfo, close: @escaping () -> Void) {
        self.store = store
        self.project = project
        self.close = close
        _name = State(initialValue: project.name)
        _purpose = State(initialValue: project.summary)
    }

    var body: some View {
        ProjectSheet(title: "Change project", action: "Save", canAct: !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !store.busy, error: store.error, close: close,
                     act: { Task { if await store.save(project, name: name, purpose: purpose) { close() } } }) {
            ProjectFields(name: $name, purpose: $purpose)
        }
    }
}
