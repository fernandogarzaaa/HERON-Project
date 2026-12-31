#if os(iOS)
import SwiftUI

/// Every kind of thing on this phone that Heron may ask for, with its switch, and the jobs at places.
struct ReachView: View {
    let model: PhoneModel
    let computer: String
    @State private var edited: PlaceJob?
    @State private var forgets = false
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var phase

    private var reach: PhoneReach { model.reach }
    private var jobs: [PlaceJob] { reach.places.jobs(for: computer) }

    var body: some View {
        List {
            Section {
                ForEach(ReachKind.allCases) { kind in
                    Toggle(isOn: Binding { reach.isOn(kind, for: computer) } set: { flip(kind, $0) }) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(kind.name)
                                Text(reach.isOn(kind, for: computer) ? kind.whenOn : "Off").font(.footnote).foregroundStyle(Look.ink2)
                            }
                        } icon: { Image(systemName: kind.symbol) }
                    }
                    if reach.isBlocked(kind, for: computer) {
                        Button("iOS doesn't allow this. Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                        .font(.footnote)
                    }
                }
            } footer: {
                Text(model.isDemo ? "This is the demo, so what you switch on here stays on this phone." : "\(model.computerName) can ask only for what is on, and only while the app is open. Jobs at places start by themselves. What it gets goes on to \(PhoneReach.list(model.readers)). What was sent already stays where it is.")
            }
            if reach.isOn(.places, for: computer) {
                Section {
                    ForEach(jobs) { job in
                        Button { edited = job } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(job.title).foregroundStyle(Look.ink)
                                Text(job.words).font(.footnote).foregroundStyle(Look.ink2).lineLimit(2)
                            }
                        }
                        .swipeActions { Button("Remove", role: .destructive) { reach.places.remove(job.id) } }
                    }
                    if reach.places.all.count < PlaceJobs.most {
                        Button("Add a place") { edited = PlaceJob(computer: computer, spot: Spot(name: "", address: "", latitude: 0, longitude: 0), leaving: false, words: "") }
                    }
                } header: { Text("Jobs at places") } footer: {
                    Text("iOS notices a place within a few minutes. It doesn't if you closed the app by swiping it away, until you open it again.")
                }
            }
        }
        .navigationTitle("What Heron can reach").navigationBarTitleDisplayMode(.inline)
        // What iOS allows may have changed in its Settings.
        .id(phase == .active)
        .sheet(item: $edited) { job in
            NavigationStack {
                PlaceJobForm(model: model, draft: job) { saved in
                    edited = nil
                    if let saved { save(saved) }
                }
                .navigationTitle("Job at a place").navigationBarTitleDisplayMode(.inline)
            }
        }
        .confirmationDialog("Forget your places?", isPresented: $forgets, titleVisibility: .visible) {
            Button("Switch off and forget \(jobs.count)", role: .destructive) { reach.turnOff(.places, for: computer) }
        } message: { Text("The jobs that start there are removed too.") }
    }

    private func flip(_ kind: ReachKind, _ on: Bool) {
        if on { Task { await reach.turnOn(kind, for: computer, readers: model.readers) } } else if kind == .places, !jobs.isEmpty { forgets = true } else { reach.turnOff(kind, for: computer) }
    }

    private func save(_ job: PlaceJob) {
        Task {
            switch await reach.places.save(job) {
            case .yes: break
            case .notYet: model.problem = "The job is saved, but iOS doesn't let \(AppName.text) notice places while it is closed yet. In Settings, under \(AppName.text), set Location to Always and switch on Precise Location."
            case .notKept: model.problem = "Your phone could not save this job. Free some space on it and try again."
            case .no: model.problem = "This job can't be saved. A job needs a place and words, and there can be \(PlaceJobs.most) at most."
            }
        }
    }
}

/// A place, arriving or leaving, and the owner's own words for the job.
struct PlaceJobForm: View {
    let model: PhoneModel
    @State var draft: PlaceJob
    /// With nil when the owner doesn't save.
    let done: (PlaceJob?) -> Void
    @State private var search = ""
    @State private var found: [Spot]?
    @State private var searching = false

    init(model: PhoneModel, draft: PlaceJob, done: @escaping (PlaceJob?) -> Void) {
        (self.model, self.done) = (model, done)
        _draft = State(initialValue: draft)
        _search = State(initialValue: draft.spot.latitude == 0 && draft.spot.longitude == 0 ? draft.spot.name : "")
    }

    private var agentName: String { model.name(of: draft.agent) }
    private var hasPlace: Bool { draft.spot.latitude != 0 || draft.spot.longitude != 0 }

    var body: some View {
        Form {
            if draft.outside { Section { Text("\(agentName) read something from outside before writing this. Check that these are your words. Each time the job starts, \(agentName) treats them as coming from outside and asks before changing or sending anything.").font(.subheadline).foregroundStyle(Look.outside) }.listRowBackground(Look.outsideSoft) }
            Section("Place") {
                if hasPlace {
                    TextField("Name", text: $draft.spot.name)
                    Text(draft.spot.address).font(.footnote).foregroundStyle(Look.ink2)
                }
                HStack {
                    TextField(hasPlace ? "Another address or name" : "Address or name, with the town", text: $search).submitLabel(.search).onSubmit(look)
                    if searching { ProgressView() } else { Button("Search", action: look).disabled(search.isEmpty) }
                }
                if let found {
                    if found.isEmpty { Text("Nothing found. Add the town, or try the address.").font(.footnote).foregroundStyle(Look.ink2) }
                    ForEach(Array(found.enumerated()), id: \.offset) { _, spot in
                        Button {
                            draft.spot = spot
                            (self.found, search) = (nil, "")
                        } label: {
                            VStack(alignment: .leading) {
                                Text(spot.name).foregroundStyle(Look.ink)
                                Text(spot.address).font(.footnote).foregroundStyle(Look.ink2)
                            }
                        }
                    }
                }
            }
            Section {
                Picker("When", selection: $draft.leaving) {
                    Text("I arrive").tag(false)
                    Text("I leave").tag(true)
                }
                .pickerStyle(.segmented)
                TextField("What should \(agentName) do then?", text: $draft.words, axis: .vertical).lineLimit(3...8)
            } footer: {
                Text("These words are sent to your computer each time, as if you had typed them. To notice the place while the app is closed, iOS has to allow location Always with Precise Location on, and asks you for it.")
            }
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { done(nil) } }
            ToolbarItem(placement: .confirmationAction) { Button("Save") { done(draft) }.disabled(!draft.isReady) }
        }
    }

    private func look() {
        guard !searching else { return }
        searching = true
        Task {
            found = (try? await model.reach.data.find(search)) ?? []
            searching = false
        }
    }
}

/// What an agent wants to know from this phone, over whichever screen is open.
struct ReachCard: View {
    let model: PhoneModel
    private var reach: PhoneReach { model.reach }

    var body: some View {
        switch reach.question {
        case .use(let kind, let readers):
            card {
                Text(kind.question).font(Look.panelTitle)
                Text(kind.what)
                Text(kind.goes(to: readers)).font(.subheadline).foregroundStyle(Look.ink2)
                Link("Privacy policy", destination: Web.privacy).font(.subheadline)
                Button(readers.isEmpty ? "Turn on" : "Turn on and send when needed") { reach.answer(.yes) }.buttonStyle(WideButton())
                Button("Not now") { reach.answer(.no) }.buttonStyle(WideButton(quiet: true))
            }
        case .next(let kind):
            card {
                Text(kind.name).font(Look.panelTitle)
                Text(kind.next ?? "")
                Text("You can change it later in Settings, under What Heron can reach.").font(.subheadline).foregroundStyle(Look.ink2)
                Button("Continue") { reach.answer(.yes) }.buttonStyle(WideButton())
            }
        case .person(let name):
            card {
                Text(name.isEmpty ? "Who do you mean?" : "Who is this?").font(Look.panelTitle)
                if !name.isEmpty { Text("Looking for \(String(name.prefix(200)))") }
                Text("Your contacts open. Only the person you pick is sent.").font(.subheadline).foregroundStyle(Look.ink2)
                Button("Choose a contact") { reach.answer(.yes) }.buttonStyle(WideButton())
                Button("Nobody") { reach.answer(.no) }.buttonStyle(WideButton(quiet: true))
            }
        case .job(let draft):
            NavigationStack {
                PlaceJobForm(model: model, draft: draft) { saved in
                    reach.answer(saved.map { PhoneReach.Reply.save($0) } ?? .no)
                }
                .navigationTitle("Save this job?").navigationBarTitleDisplayMode(.inline)
            }
            .id(draft.id)
            .accessibilityAddTraits(.isModal)
        case nil:
            if let job = model.missedJob {
                card {
                    Text(job.title).font(Look.panelTitle)
                    let when = job.last.map { "At \($0.formatted(date: .abbreviated, time: .shortened)), your" } ?? "Your"
                    Text(model.isDemo ? "With your own computer paired, this job would have started by itself:"
                         : job.unconfirmed == true ? "\(when) computer didn't confirm this job. It may have started already, so look at your conversations first:" : "\(when) computer didn't take this job:")
                    Text(job.words).frame(maxWidth: .infinity, alignment: .leading).padding(12).background(Look.raised, in: .rect(cornerRadius: 12))
                    Button("Start it now") { Task { await model.start(job) } }.buttonStyle(WideButton())
                    Button("Skip it this time") { reach.places.settle(job.id) }.buttonStyle(WideButton(quiet: true))
                }
            }
        }
    }

    private func card(@ViewBuilder _ content: () -> some View) -> some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 14, content: content)
                .foregroundStyle(Look.ink)
                .padding(22)
                .background(Look.window, in: .rect(cornerRadius: 26))
                .padding(20)
        }
        .accessibilityAddTraits(.isModal)
    }
}
#endif
