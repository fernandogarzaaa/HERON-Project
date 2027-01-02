import AppKit
import SwiftUI
import UniformTypeIdentifiers
import HeronCore
import HeronInspector

/// The Jobs page: start a ready-made job, share one, or open a file from someone else.
struct JobsView: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @State private var starting: SharedRow?
    @State private var removing: SharedRow?

    private var store: JobsStore { model.jobs }

    var body: some View {
        ScreenScaffold(loading: store.loadState.isLoading, failure: store.loadState.failureText, isEmpty: store.jobs == nil,
                       empty: EmptyStateView(title: "Jobs", text: "The list of jobs did not load.")) {
            VStack(alignment: .leading, spacing: Spacing.s5) {
                onSchedule
                // A sheet shows its own.
                if let error = store.error, store.outgoing == nil, store.incoming == nil, starting == nil {
                    Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                }
                if let note = store.note { Text(note).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true) }
                if let jobs = store.jobs {
                    if jobs.shown.isEmpty {
                        VStack(alignment: .leading, spacing: Spacing.s2) {
                            heading(Destination.shown.title, "Show \(model.agentName) a task") { model.go(.shown) }
                            Text("Do a task once while \(model.agentName) follows along. After that you can just ask for it.")
                                .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        section(Destination.shown.title, jobs.shown, link: "All of them") { model.go(.shown) }
                    }
                    if !jobs.files.isEmpty { section("From someone else", jobs.files) }
                    section("Ready-made", jobs.ready)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task { await store.load(); await model.schedules.load() }
        .fileImporter(isPresented: Bindable(store).choosesFile, allowedContentTypes: [.data]) { result in
            if case .success(let url) = result { Task { await store.open(url) } }
        }
        .sheet(item: $starting) { row in
            StartJobSheet(model: model, row: row, onClose: { starting = nil })
        }
        .modifier(SharingSheets(store: store))
        .confirmationDialog("Remove this job?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { row in
            Button("Remove “\(row.job.name)”", role: .destructive) { Task { await store.remove(row) } }
        } message: { _ in Text("Conversations you already had stay.") }
    }

    private func heading(_ title: String, _ link: String, action: @escaping () -> Void) -> some View {
        HStack {
            SectionLabel(title)
            Spacer()
            Button(link, action: action).buttonStyle(HButtonStyle(.link))
        }
    }

    /// The jobs that run by themselves, soonest first. All of them, with pages and triggers, are one click away.
    private var onSchedule: some View {
        let all = model.schedules.active + model.schedules.pages.filter(\.enabled)
        let rows = all.sorted { ($0.nextRun ?? .distantFuture) < ($1.nextRun ?? .distantFuture) }
        return VStack(alignment: .leading, spacing: Spacing.s2) {
            heading(Destination.schedules.title, rows.isEmpty ? "Set one up" : "All schedules") { model.go(.schedules) }
            if rows.isEmpty {
                Text("Nothing runs by itself yet. A morning brief is a good first one.").font(HeronFont.callout).foregroundStyle(theme.ink2)
            } else {
                RowGroup {
                    ForEach(Array(rows.prefix(5).enumerated()), id: \.element.id) { index, item in
                        if index > 0 { RowDivider() }
                        Button { model.go(.schedules) } label: {
                            HStack(spacing: Spacing.s3) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.name).font(HeronFont.body.weight(.medium)).foregroundStyle(theme.ink).lineLimit(1)
                                    Text(item.trigger).font(HeronFont.callout).foregroundStyle(theme.ink2).lineLimit(1)
                                }
                                Spacer(minLength: Spacing.s2)
                                if let next = item.nextRun { Text("Next \(HomeWords.moment(next))").font(HeronFont.callout).monospacedDigit().foregroundStyle(theme.ink2) }
                                Image(systemName: "chevron.right").font(HeronFont.sub).foregroundStyle(theme.ink3).accessibilityHidden(true)
                            }
                            .padding(.horizontal, Spacing.s4).padding(.vertical, 10).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func section(_ title: String, _ rows: [SharedRow], link: String? = nil, action: @escaping () -> Void = {}) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            if let link { heading(title, link, action: action) } else { SectionLabel(title) }
            RowGroup {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 { RowDivider() }
                    jobRow(row)
                }
            }
        }
    }

    private func jobRow(_ row: SharedRow) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.s3) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Spacing.s2) {
                    Text(row.job.name).foregroundStyle(theme.ink).lineLimit(2)
                    if row.isBorrowed { FromOtherTag() }
                }
                if row.isBorrowed, let at = row.at {
                    Text("Added \(Date(timeIntervalSince1970: at).formatted()) · \(String(row.key.suffix(6)))")
                        .font(HeronFont.callout).foregroundStyle(theme.ink2)
                }
                if !row.job.about.isEmpty {
                    Text(row.job.about).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                }
                if let bot = row.bot { Text("\(bot.name) does this one.").font(HeronFont.callout).foregroundStyle(theme.ink2) }
            }
            Spacer(minLength: Spacing.s2)
            Button("Look and start") { store.clearError(); starting = row }.buttonStyle(HButtonStyle(.secondary)).accessibilityLabel("Look at “\(row.job.name)” and start it")
            Button("Share…") { Task { await store.share(row) } }.buttonStyle(HButtonStyle(.link)).accessibilityLabel("Share “\(row.job.name)”")
            if row.isBorrowed {
                Button("Remove…") { removing = row }.buttonStyle(HButtonStyle(.link)).accessibilityLabel("Remove “\(row.job.name)”")
            }
        }
        .disabled(store.isBusy)
        .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
    }
}

/// Marks what someone else wrote.
struct FromOtherTag: View {
    var body: some View { HTag("From someone else", tone: .outside, symbol: "person.crop.circle.badge.questionmark") }
}

/// The sheets for a file going out and one coming in, on every page with a Share button.
struct SharingSheets: ViewModifier {
    let store: JobsStore

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: Binding(get: { store.outgoing != nil }, set: { if !$0 { store.outgoing = nil } })) { ShareSheet(store: store) }
            .sheet(isPresented: Binding(get: { store.incoming != nil }, set: { if !$0 { store.incoming = nil } })) { ArrivalSheet(store: store) }
    }
}

/// A job's steps and rules, to read.
private struct JobWords: View {
    let job: SharedJob
    /// Someone else wrote it, so a step they ask of the owner is marked.
    let isBorrowed: Bool
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            ForEach(Array(job.steps.enumerated()), id: \.element.id) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: Spacing.s2) {
                    Text("\(index + 1).").foregroundStyle(theme.ink3).monospacedDigit().frame(minWidth: 22, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: step.text).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                        if let note = JobsStore.stepNote(step) { Text(note).font(HeronFont.callout).foregroundStyle(theme.ink2) }
                        if isBorrowed, JobsStore.isOwners(step) { HTag("Asked by someone else", tone: .outside) }
                    }
                }
                .accessibilityElement(children: .combine)
            }
            if !job.rules.isEmpty {
                SectionLabel(isBorrowed ? "Rules that came with it" : "Rules")
                Text(verbatim: job.rules).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The frame of the sheets here: what is in it scrolls, and the buttons stay in view.
private struct JobSheetFrame<Content: View, Buttons: View>: View {
    let title: String
    var isBorrowed = false
    let error: String?
    @ViewBuilder let content: Content
    @ViewBuilder let buttons: Buttons
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            HStack(spacing: Spacing.s2) {
                Text(verbatim: title).font(HeronFont.title2).foregroundStyle(theme.ink)
                if isBorrowed { FromOtherTag() }
            }
            HScroll {
                VStack(alignment: .leading, spacing: Spacing.s3) { content }.frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, Spacing.s2)
            }
            if let error { Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: Spacing.s2) { Spacer(); buttons }
        }
        .padding(Spacing.s6)
        .frame(width: 560, height: 600)
    }
}

/// Everything the job does, and the values it needs.
private struct StartJobSheet: View {
    let model: AppModel
    let row: SharedRow
    let onClose: () -> Void
    @Environment(\.heronTheme) private var theme
    @State private var values: [String: String] = [:]
    @State private var policy: JobModelPolicy = .configured
    @State private var review: JobModelReview?

    private var store: JobsStore { model.jobs }

    var body: some View {
        JobSheetFrame(title: row.job.name, isBorrowed: row.isBorrowed, error: store.error) {
            if !row.job.about.isEmpty { Text(verbatim: row.job.about).foregroundStyle(theme.ink2) }
            JobWords(job: row.job, isBorrowed: row.isBorrowed)
            JobModelPrivacy(client: model.client, schedule: nil, selection: $policy, review: $review)
                .disabled(store.isBusy)
            ForEach(row.job.inputs) { input in
                VStack(alignment: .leading, spacing: Spacing.s1) {
                    Text(verbatim: input.name.prefix(1).uppercased() + input.name.dropFirst()).foregroundStyle(theme.ink)
                    TextField(input.changes ? "Leave empty to let \(row.bot?.name ?? model.agentName) find it or ask" : "", text: value(input)).textFieldStyle(.roundedBorder).accessibilityLabel(input.name)
                }
            }
        } buttons: {
            Button("Cancel", action: onClose).buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
            Button("Start") { start() }.buttonStyle(HButtonStyle(.primary)).disabled(store.isBusy || isMissingOne || review == nil || policy == .unavailable)
        }
    }

    /// What was filled in once is there again.
    private func text(_ input: ShownInput) -> String { values[input.name] ?? (input.changes ? "" : input.value) }

    private func value(_ input: ShownInput) -> Binding<String> { Binding(get: { text(input) }, set: { values[input.name] = $0 }) }

    private var isMissingOne: Bool {
        row.job.inputs.contains { !$0.changes && text($0).trimmingCharacters(in: .whitespaces).isEmpty }
    }

    private func start() {
        let all = Dictionary(row.job.inputs.map { ($0.name, text($0).trimmingCharacters(in: .whitespaces)) }, uniquingKeysWith: { $1 })
        guard review != nil, policy != .unavailable else { return }
        Task { if await model.startJob(row, values: all, policy: policy) { onClose() } }
    }
}

/// What goes in a file. The owner reads and changes all of it before it is saved.
private struct ShareSheet: View {
    let store: JobsStore
    @Environment(\.heronTheme) private var theme

    var body: some View {
        if let out = store.outgoing {
            JobSheetFrame(title: "Share “\(out.thing.name)”", error: store.error) {
                line(out.thing.isBot
                    ? "This is everything in the file, together with its look and voice. Its account, model, permissions, rules and memories stay here."
                    : "This is everything in the file. What you filled in stays here: the other person fills in their own.")
                if out.again {
                    Text("More was taken out of what you typed. Look at it once more, then save.").foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                }
                if let removed = JobsStore.removedLine(out.removed) { line(removed) }
                if !out.lookAt.isEmpty {
                    line("Is any of this private? \(out.lookAt.map { "“\($0)”" }.joined(separator: ", ")). Change it below if so.")
                }
                fields(out)
            } buttons: {
                if store.isBusy { ProgressView().controlSize(.small).accessibilityHidden(true) }
                Button("Cancel") { store.outgoing = nil }.buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
                Button("Save the file…") { Task { await save() } }.buttonStyle(HButtonStyle(.primary)).disabled(store.isBusy)
            }
        }
    }

    private func line(_ text: String) -> some View {
        Text(verbatim: text).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func fields(_ out: JobsStore.Outgoing) -> some View {
        if let job = out.thing.job {
            field("Name", Binding(get: { store.outgoing?.thing.job?.name ?? "" }, set: { store.outgoing?.thing.job?.name = $0 }))
            jobFields(job, Binding(get: { store.outgoing?.thing.job ?? job }, set: { store.outgoing?.thing.job = $0 }))
        } else if let bot = out.thing.bot {
            field("Name", botText(\.name))
            field("Who it is", botText(\.title))
            field("Personality", botText(\.personality))
            field("Good at, with commas", Binding(get: { store.outgoing?.expertise ?? "" }, set: { store.outgoing?.expertise = $0 }))
            field("How it works", botText(\.instructions))
            ForEach(Array(bot.jobs.enumerated()), id: \.offset) { index, job in
                SectionLabel("Job: \(job.name)")
                jobFields(job, Binding(get: { jobSent(index) ?? job }, set: { if jobSent(index) != nil { store.outgoing?.thing.bot?.jobs[index] = $0 } }))
            }
            if !store.all.isEmpty { jobsToSend(out) }
        }
    }

    private func jobSent(_ index: Int) -> SharedJob? {
        guard let jobs = store.outgoing?.thing.bot?.jobs, jobs.indices.contains(index) else { return nil }
        return jobs[index]
    }

    private func jobsToSend(_ out: JobsStore.Outgoing) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Jobs to send with it")
            line("Choosing a job starts this page again.")
            ForEach(store.all) { row in
                HCheckbox(isOn: Binding(get: { out.jobs.contains(row.key) }, set: { _ in Task { await store.toggle(row) } }), label: row.job.name)
            }
        }
        .disabled(store.isBusy)
    }

    private func botText(_ path: WritableKeyPath<SharedBot, String>) -> Binding<String> {
        Binding(get: { store.outgoing?.thing.bot?[keyPath: path] ?? "" }, set: { store.outgoing?.thing.bot?[keyPath: path] = $0 })
    }

    @ViewBuilder private func jobFields(_ job: SharedJob, _ edited: Binding<SharedJob>) -> some View {
        field("What it does", edited.about)
        ForEach(Array(job.steps.enumerated()), id: \.offset) { index, step in
            field("Step \(index + 1)", Binding(get: { edited.wrappedValue.steps.indices.contains(index) ? edited.wrappedValue.steps[index].text : step.text },
                                               set: { if edited.wrappedValue.steps.indices.contains(index) { edited.wrappedValue.steps[index].text = $0 } }))
        }
        field("Rules", edited.rules)
        if !job.inputs.isEmpty {
            line("The other person fills in: \(job.inputs.map(\.name).joined(separator: ", ")). In a step, [[name]] is where it goes.")
        }
    }

    private func field(_ label: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            Text(label).foregroundStyle(theme.ink)
            TextField("", text: text, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(1...8).accessibilityLabel(label)
        }
    }

    private func save() async {
        guard let file = await store.pack() else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = file.name
        panel.prompt = "Save"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(file.text.utf8).write(to: url, options: .atomic)
            store.saved(as: url.lastPathComponent)
        } catch {
            store.couldNotSave(error)
        }
    }
}

/// A file from someone: all of it, before anything is kept.
private struct JobComparisonDetails: View {
    let change: SharedJobComparison
    let job: SharedJob
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text("Compared with “\(change.name)”").font(HeronFont.headline)
            Text("Added \(Date(timeIntervalSince1970: change.at).formatted()) · \(String(change.key.suffix(6)))")
                .font(HeronFont.callout).foregroundStyle(theme.ink2)
            if change.samePlan { Text("The steps, rules, description and inputs match.") }
            ForEach(change.newDestinations, id: \.self) { destination in
                risk("New destination · \(destination)")
            }
            ForEach(change.insertedSteps, id: \.number) { addition in
                if addition.external {
                    risk("New external action or approval · Step \(addition.number) · \(addition.step.text)")
                } else {
                    Text(verbatim: "Added step \(addition.number) · \(addition.step.text)")
                }
            }
            ForEach(change.removedSteps, id: \.number) { removal in
                risk("Removed step or check \(removal.number) · \(removal.step.text)")
            }
            if let earlier = change.previousRules {
                if !earlier.isEmpty { risk("Rules removed or revised · \(earlier)") }
                if !job.rules.isEmpty { Text(verbatim: "New rules · \(job.rules)") }
            }
            if let earlier = change.previousAbout {
                Text(verbatim: "Previous description · \(earlier.isEmpty ? "None" : earlier)")
            }
            ForEach(change.changedInputs, id: \.name) { input in
                Text(verbatim: input.summary)
            }
            if !change.localInputs.isEmpty {
                Text(verbatim: "Local values stay here · \(change.localInputs.joined(separator: ", "))")
            }
            if change.linkedBot { Text("The earlier copy keeps its bot. The new one has no assigned bot.") }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(Spacing.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.outsideSoft, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .contain)
    }

    private func risk(_ message: String) -> some View {
        Label { Text(verbatim: message) } icon: { Image(systemName: "exclamationmark.triangle") }
            .foregroundStyle(theme.danger)
    }
}

private struct ArrivalSheet: View {
    let store: JobsStore
    @Environment(\.heronTheme) private var theme

    var body: some View {
        if let new = store.incoming {
            let thing = new.arrival.file
            JobSheetFrame(title: thing.name, isBorrowed: true, error: store.error) {
                Text(thing.isBot ? "A bot. Read what it is told to do before you add it." : "Saving adds an inactive copy. Your existing jobs, values, bot choices and permissions stay unchanged.")
                    .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                if !new.arrival.addresses.isEmpty {
                    warning("It names these addresses: \(new.arrival.addresses.joined(separator: ", ")). Add it only if you expect them.")
                }
                if new.arrival.hidden > 0 {
                    warning("Heron took out \(new.arrival.hidden) hidden \(new.arrival.hidden == 1 ? "character" : "characters"). That is unusual in an honest file.")
                }
                if let job = thing.job {
                    if let notice = new.arrival.comparisonNotice {
                        Text(notice).fixedSize(horizontal: false, vertical: true)
                    }
                    let steps = new.arrival.stepsToReview
                    if !steps.isEmpty {
                        let label = steps.count == 1 ? "Step" : "Steps"
                        warning("External actions or approvals · \(label) \(steps.map(String.init).joined(separator: ", "))")
                    }
                    let remembered = new.arrival.rememberedInputNames
                    if !remembered.isEmpty {
                        Text(verbatim: "This Mac will remember values you enter when you run the job · \(remembered.joined(separator: ", "))")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(new.arrival.comparisons ?? []) { difference in
                        JobComparisonDetails(change: difference, job: job)
                    }
                    tell("What it does", job.about)
                    SectionLabel("Steps")
                    JobWords(job: job, isBorrowed: true)
                } else if let bot = thing.bot {
                    tell("Who it is", bot.title)
                    tell("Personality", bot.personality)
                    tell("Good at", bot.expertise.joined(separator: ", "))
                    tell("How it works", bot.instructions)
                    ForEach(Array(bot.jobs.enumerated()), id: \.offset) { _, job in
                        SectionLabel("Job: \(job.name)")
                        if !job.about.isEmpty { Text(verbatim: job.about).foregroundStyle(theme.ink) }
                        JobWords(job: job, isBorrowed: true)
                    }
                }
                Text(JobsStore.allowsNothing).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                if new.needsName {
                    VStack(alignment: .leading, spacing: Spacing.s1) {
                        Text("Another name for it").foregroundStyle(theme.ink)
                        TextField("", text: Binding(get: { store.incoming?.newName ?? "" }, set: { store.incoming?.newName = $0 }))
                            .textFieldStyle(.roundedBorder).accessibilityLabel("Another name for it")
                    }
                }
            } buttons: {
                // Return adds nothing: it has to be chosen.
                Button("Don't add") { store.incoming = nil }.buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
                Button(new.arrival.isRevision ? "Save inactive copy" : (thing.isBot ? "Add this bot" : "Add this job")) { Task { _ = await store.add() } }.buttonStyle(HButtonStyle(.primary)).disabled(store.isBusy)
            }
        }
    }

    private func warning(_ text: String) -> some View {
        Label { Text(verbatim: text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "exclamationmark.triangle") }
            .foregroundStyle(theme.danger)
    }

    @ViewBuilder private func tell(_ label: String, _ text: String) -> some View {
        if !text.isEmpty {
            SectionLabel(label)
            Text(verbatim: text).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Above a conversation that follows something from someone else.
struct BorrowedBar: View {
    @Environment(\.heronTheme) private var theme

    var body: some View {
        Label { Text(JobsStore.borrowedChat).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "person.crop.circle.badge.questionmark") }
            .foregroundStyle(theme.outside)
            .padding(.horizontal, Spacing.s4).padding(.vertical, Spacing.s2 + 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.outsideSoft)
            .accessibilityElement(children: .combine)
    }
}
