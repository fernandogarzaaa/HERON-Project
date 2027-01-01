#if os(iOS)
import SwiftUI

/// Every job in one list: what is being worked on, what waits for the owner, and what comes next.
struct JobsView: View {
    let model: PhoneModel
    let read: (String) -> Void
    /// Shows an agent's question on the lake.
    let ask: (PhoneModel.JobQuestion) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var loading = true
    @State private var opening: PhoneModel.JobQuestion?

    var body: some View {
        NavigationStack {
            List {
                Section { AwayNote(model: model).listRowInsets(EdgeInsets()) }.listRowBackground(Color.clear)
                if model.jobs?.paused == true {
                    Section { Label("\(AppName.text) is paused at your computer, so no job starts by itself. Switch it on there.", systemImage: "pause.circle").font(.subheadline) }
                }
                if model.status == .awake, !model.needs.isEmpty {
                    Section("Waits for you") {
                        ForEach(model.needs) { need in
                            let question = model.jobQuestion(need)
                            Button { opening = question } label: {
                                row(need.title(who: model.who(need)), need.summary) {
                                    if opening == question { ProgressView() }
                                    else { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Look.waitingMark) }
                                }
                            }
                        }
                    }
                }
                if let jobs = model.jobs { lists(jobs) } else if model.status == .awake, loading {
                    HStack(spacing: 10) { ProgressView(); Text("Asking your computer").foregroundStyle(Look.ink2) }
                } else if model.status == .awake {
                    Button("Couldn't load jobs. Try again") { Task { await load() } }
                }
            }
            .disabled(opening != nil)
            .task(id: opening) {
                guard let question = opening else { return }
                let current = await model.checkJobQuestion(question)
                guard !Task.isCancelled, opening == question else { return }
                opening = nil
                if current, model.visitSelection == question.computerSession { ask(question) }
            }
            .navigationTitle("Your jobs").navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: Int.self) { JobView(model: model, id: $0, read: read) }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .refreshable {
                _ = await model.loadNeeds()
                await load()
            }
        }
        .modifier(Around(model: model))
        .task { await load() }
    }

    private func load() async {
        loading = true
        await model.loadJobs()
        loading = false
    }

    @ViewBuilder
    private func lists(_ jobs: Jobs) -> some View {
        // What waits is not at work, although its conversation is open.
        let waiting = Set(model.needs.map(\.sessionId)), now = jobs.now.filter { !waiting.contains($0.sessionId) }
        if jobs.readOnly == true {
            Label("You can view jobs here. Make changes on your Mac.", systemImage: "eye")
                .font(.subheadline).foregroundStyle(Look.ink2)
        }
        if !now.isEmpty {
            Section("Being worked on") {
                ForEach(now) { one in
                    Button { read(one.sessionId) } label: {
                        row(one.title.isEmpty ? "A conversation" : one.title, model.name(of: one.agent)) { Face(look: model.look(of: one.agent), size: 32) }
                    }
                }
            }
        }
        if !jobs.next.isEmpty { Section("Comes next") { ForEach(jobs.next, content: link) } }
        if !jobs.onEvents.isEmpty { Section("When something happens") { ForEach(jobs.onEvents, content: link) } }
        if !jobs.off.isEmpty { Section("Paused") { ForEach(jobs.off, content: link) } }
        if jobs.jobs.isEmpty {
            Section {
                let status = now.isEmpty && model.needs.isEmpty ? "Nothing is going on." : "No job is planned."
                Text("\(status) Ask \(model.mainName) for something that repeats, such as \u{201C}Tell me the news every morning at eight\u{201D}.")
                    .foregroundStyle(Look.ink2)
            }
        }
    }

    private func link(_ job: Jobs.Job) -> some View {
        NavigationLink(value: job.id) {
            row(job.name, job.running ? "Running now" : JobWords.when(job)) {
                Image(systemName: !job.on ? "pause.circle" : job.kind == .event ? "bolt" : "clock").foregroundStyle(job.running ? Look.accent : Look.ink2)
            }
        }
        .swipeActions {
            if model.jobs?.readOnly != true {
                if job.on {
                    Button("Pause") { Task { await model.turn(job, on: false) } }
                } else if job.mayResume {
                    Button("Go on") { Task { await model.turn(job, on: true) } }
                }
            }
        }
    }

    private func row(_ title: String, _ more: String, @ViewBuilder mark: () -> some View) -> some View {
        HStack(spacing: 12) {
            mark().frame(width: 32).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(Look.ink).lineLimit(2)
                Text(more).font(.subheadline).foregroundStyle(Look.ink2).lineLimit(2)
            }
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }
}

enum JobWords {
    /// "Every weekday, next tomorrow at 8:00". The time is this phone's.
    static func when(_ job: Jobs.Job) -> String {
        guard job.on, let next = job.next else { return job.when }
        let time = moment(next)
        return job.kind == .once ? "Once, \(time)" : "\(job.when), next \(time)"
    }

    static func moment(_ at: Double) -> String {
        let date = Date(timeIntervalSince1970: at), calendar = Calendar.current, time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(date) { return "today at \(time)" }
        if calendar.isDateInTomorrow(date) { return "tomorrow at \(time)" }
        if calendar.isDateInYesterday(date) { return "yesterday at \(time)" }
        return "\(date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))) at \(time)"
    }
}

/// One job: when it runs, what it said last, and what can be done with it from here.
private struct JobView: View {
    let model: PhoneModel
    let id: Int
    let read: (String) -> Void
    @State private var working = false
    /// All of the job is shown, for a signed yes.
    @State private var asks = false
    @State private var setsUp = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let job = model.jobs?.jobs.first(where: { $0.id == id }) { show(job) } else { Text("This job no longer exists.").foregroundStyle(Look.ink2) }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(20)
        }
        .foregroundStyle(Look.ink).background(Look.window)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $setsUp) { ApproveSetup(model: model) }
    }

    @ViewBuilder
    private func show(_ job: Jobs.Job) -> some View {
        Text(job.name).font(Look.panelTitle).accessibilityAddTraits(.isHeader)
        Text(job.running ? "Running now" : job.on ? JobWords.when(job) : "Paused. \(job.when).").foregroundStyle(Look.ink2)
        if let policy = job.modelPolicy {
            Label("AI privacy · \(policy.title)", systemImage: "lock.shield")
                .font(.subheadline.weight(.semibold)).foregroundStyle(Look.ink2)
            Text("Applies to AI requests and fallback models. Change this setting on your Mac.")
                .font(.footnote).foregroundStyle(Look.ink2)
        }
        if job.running, let session = model.jobs?.now.first(where: { $0.job == id })?.sessionId {
            Button("Read along") { read(session) }.fontWeight(.semibold).frame(minHeight: 44)
        }
        if model.jobs?.readOnly == true {
            Label("You can view this job here. Make changes on your Mac.", systemImage: "eye")
                .font(.subheadline).foregroundStyle(Look.ink2)
        } else if job.on {
            if asks {
                NeedCard(model: model, need: Need(kind: .job(id), tool: "run_job", summary: job.name, phoneMayAllow: false, phoneMaySign: true)) { yes in
                    asks = false
                    if yes { model.began(job) }
                }
            } else { runs(job) }
            Button("Pause") { turn(job, on: false) }.buttonStyle(WideButton(quiet: true)).disabled(working)
        } else if job.mayResume {
            Button("Go on with it") { turn(job, on: true) }.buttonStyle(WideButton()).disabled(working)
            Text(job.kind == .repeats ? "It goes on at its next usual time." : "It goes on as before. If its time has passed, it runs soon after.").font(.footnote).foregroundStyle(Look.ink2)
        } else {
            Label("It was switched off at your computer. Switch it on there.", systemImage: "laptopcomputer").font(.subheadline).foregroundStyle(Look.ink2)
        }
        if let result = job.result, !result.isEmpty {
            Divider()
            Text(job.last.map { "Last time, \(JobWords.moment($0))" } ?? "Last time").font(.subheadline.weight(.semibold))
            ReplyText(text: result)
        }
    }

    /// The way to run it now, or what is missing for that.
    @ViewBuilder
    private func runs(_ job: Jobs.Job) -> some View {
        let signs = job.needsFace && !model.isDemo
        if signs, model.approving != .on {
            if model.canSign { Button(model.approving == .waiting ? "Show the six numbers" : "Allow things from this iPhone") { setsUp = true }.fontWeight(.semibold).frame(minHeight: 44) }
            Text("To run this job from here, \(AppName.text) needs your yes with \(Owner.face), because it may do things without asking or uses your own AI plan. You can always run it at your computer.").font(.footnote).foregroundStyle(Look.ink2)
        } else {
            Button("Run now") { if signs { asks = true } else { run(job) } }.buttonStyle(WideButton())
                .disabled(working || job.running || model.jobs?.paused == true || (Owner.way == nil && !model.isDemo))
            Text(Owner.way == nil && !model.isDemo ? "Set a passcode on this phone to run jobs from here." : "It runs as it does at its usual time. What needs your yes still waits for you.").font(.footnote).foregroundStyle(Look.ink2)
        }
    }

    private func run(_ job: Jobs.Job) {
        working = true
        Task {
            let isDemo = model.isDemo
            let began = await model.run(job) {
                if isDemo { return true }
                return await Owner.confirm("Run \u{201C}\(job.name)\u{201D} on your computer")
            }
            if began { Buzz.tap() }
            working = false
        }
    }

    private func turn(_ job: Jobs.Job, on: Bool) {
        working = true
        Task {
            await model.turn(job, on: on)
            working = false
        }
    }
}
#endif
