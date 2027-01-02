import Foundation
import HeronAvatar
import HeronInspector
import HeronPlaces

/// A made-up computer, to try the app without one. Nothing leaves the phone.
public actor DemoLink: HeronLink {
    private var asks: [Need] = [
        Need(kind: .live("demo-1"), tool: "write_file", summary: "site/pictures.md", detail: "cover.jpg   4.1 MB to 380 KB\nteam.jpg    2.8 MB to 240 KB", sessionId: "demo-pictures", phoneMayAllow: true),
    ]
    private var planned = DemoLink.plans()
    private var quiet = QuietHours(from: "22:30", to: "07:00", utcOffset: TimeZone.current.secondsFromGMT())
    private var rules = AskRules(rules: ["Before a connected app sends something"], offers: [.init(id: "commands", words: "Before running a command"), .init(id: "files", words: "Before changing a file"), .init(id: "sites", words: "Before clicking or typing on a website")])
    private var chats: [Transcript] = [
        Transcript(id: "demo-pictures", title: "Make the pictures smaller", messages: [
            .init(role: "user", content: "Make the pictures on the website smaller."),
            .init(role: "assistant", content: "I measured all of them. Two are far too big. I'd like to write down their new sizes first."),
        ], busy: true, team: false),
        Transcript(id: "demo-dark", title: "Check the dark mode", messages: [.init(role: "user", content: "Check every page in dark mode.")], busy: true, team: false),
        Transcript(id: "demo-mail", title: "Sort the new emails", messages: [.init(role: "user", content: "Sort the new emails.")], busy: true, team: false),
        Transcript(id: "demo-lisbon", title: "Trip plan for Lisbon", messages: [
            .init(role: "user", content: "Plan three days in Lisbon."),
            .init(role: "assistant", content: "Day 1: Alfama on foot, then the castle before sunset.\n\nDay 2: Belém by tram, and the tile museum after lunch.\n\nDay 3: a train to Sintra. Go early, it fills up by ten."),
        ], busy: false, team: false),
        Transcript(id: "demo-menu", title: "Fix the menu on phones", messages: [
            .init(role: "user", content: "The menu covers the page on phones."),
            .init(role: "assistant", content: "Fixed. The menu now closes when you tap beside it, and the page can't scroll behind it."),
        ], busy: false, team: false),
    ]
    private var done = Finished(total: 213, byAgent: ["heron": 148, "willow": 24, "reed": 32, "mango": 9], latest: [
        .init(sessionId: "demo-lisbon", title: "Trip plan for Lisbon", agent: "heron", at: Date.now.timeIntervalSince1970 - 5_000),
        .init(sessionId: "demo-menu", title: "Fix the menu on phones", agent: "willow", at: Date.now.timeIntervalSince1970 - 9_000),
    ])
    /// What works in each conversation, and on what.
    private var working = ["demo-pictures": ("willow", "site/pictures.md"), "demo-dark": ("reed", "Comparing colours"), "demo-mail": ("mango", "Reading 12 emails")]
    private var clothes: [String: AgentLook]
    private var shelf: [Int: PageReading] = [
        1: PageReading(artifact: LittlePage(id: 1, kind: .tracker, title: "Lisbon trip", preview: "Passports, tickets, sun cream", pinned: true, sessionId: "demo-lisbon", at: Date.now.timeIntervalSince1970 - 4_000), content: PageTable(columns: [.init("Thing"), .init("Packed", "check"), .init("Who", "choice", options: ["Me", "Sam", "Both"]), .init("Note")], rows: [
            ["Passports", "true", "Both", ""], ["Train tickets to Sintra", "true", "Me", "Leaves at 8:10"], ["Sun cream", "false", "Sam", ""], ["Rain jacket", "false", "Me", "Showers on Thursday"], ["Plug adapter", "false", "Me", ""],
        ]).json),
        2: PageReading(artifact: LittlePage(id: 2, kind: .document, title: "Three days in Lisbon", preview: "Alfama on foot, then the castle", sessionId: "demo-lisbon", at: Date.now.timeIntervalSince1970 - 5_000), content: "## Day 1\n\n- [x] Alfama on foot\n- [ ] The castle before sunset\n\n## Day 2\n\n- [ ] Belém by tram\n- [ ] The tile museum after lunch\n\n## Day 3\n\n- [ ] A train to Sintra. Go early, it fills up by ten."),
    ]
    private var chosen = DemoVoices.first.compactMapValues { id in DemoVoices.all.first { $0.id == id } }
    private var team = [("heron", "Heron"), ("willow", "Willow"), ("mango", "Mango"), ("reed", "Reed")]
    private var home = HeronPlace()
    private var stage = VisitRecord()
    private var crews: [TeamChat] = []
    private var talks: [String: Task<Void, Never>] = [:]
    private var minds: [String: ModelPick] = ["willow": ModelPick(account: "chatgpt")]
    private var listeners: [UUID: AsyncThrowingStream<HeronEvent, Error>.Continuation] = [:]
    private var inheritEnabled = false
    private var inheritOnLimit = InheritedSessions.OnLimit.auto

    public init(visit: VisitRecord = VisitRecord(), look mainLook: AgentLook = AgentLook()) {
        stage = visit
        func look(_ body: String, _ color: String, _ outfit: String, _ hat: String = "none", _ glasses: String = "none") -> AgentLook {
            var look = AgentLook()
            (look.body, look.color, look.outfit, look.hat, look.glasses, look.wear) = (body, color, outfit, hat, glasses, "none")
            return look
        }
        clothes = ["heron": mainLook, "willow": look("fox", "clay", "lagoon", "headphones"), "mango": look("robot", "sky", "clay"), "reed": look("frog", "reed", "rose", "none", "round")]
        asks[0].askRule = .init(id: "files", words: "Before changing a file")
    }

    public func hello() -> Hello { Hello(computer: "Demo computer", hosts: [], ready: true) }

    public func notify(at address: PushAddress?) {}

    public func today() -> Today {
        let ten = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: .now)
        var today = Today(events: [.init(title: "Design review", start: ten?.timeIntervalSince1970)], dueTasks: [.init(id: 1, title: "Write the invoice", overdue: false, outside: false)], newMail: 3)
        today.lakeWeather = "clear"
        today.lakeWhy = "Clear sky. A light day."
        return today
    }

    public func workers() -> [Worker] {
        team.map { id, name in
            let job = working.first { $0.value.0 == id }
            let waits = asks.contains { $0.sessionId == job?.key }
            return Worker(id: id, name: name, state: waits ? .waiting : job == nil ? .idle : .working, saved: true, sessionId: job?.key, tool: nil, detail: job?.value.1)
        }
    }

    public func conversations() -> [Conversation] { chats.map { Conversation(id: $0.id, title: $0.title, updatedAt: Date.now.timeIntervalSince1970) } }

    public func transcript(_ id: String) throws -> Transcript {
        guard let chat = chats.first(where: { $0.id == id }) else { throw LinkError.refused("That conversation no longer exists.") }
        return chat
    }

    public func needs() -> [Need] { asks }
    public func finished() -> Finished { done }

    private static func plans() -> [Jobs.Job] {
        func at(_ hour: Int) -> Double? { Calendar.current.nextDate(after: .now, matching: DateComponents(hour: hour, minute: 0), matchingPolicy: .nextTime)?.timeIntervalSince1970 }
        return [
            .init(id: 1, name: "Morning news", kind: .repeats, when: "Every day", on: true, next: at(8), last: Date.now.timeIntervalSince1970 - 40_000, result: "Three things today: rain until noon, your train is on time, and the review moved to ten.", mayResume: false, running: false),
            .init(id: 2, name: "Tidy the downloads folder", kind: .repeats, when: "Every day", on: true, next: at(18), last: nil, result: nil, mayResume: false, running: false),
            .init(id: 3, name: "Sum up mail from the school", kind: .event, when: "When an email arrives from or about \"school\"", on: true, next: nil, last: nil, result: nil, mayResume: false, running: false),
        ]
    }

    public func jobs() -> Jobs {
        Jobs(paused: false, now: working.map { id, work in .init(sessionId: id, title: chats.first { $0.id == id }?.title ?? "", agent: work.0, job: nil) }.sorted { $0.id < $1.id }, jobs: planned)
    }

    public func turn(job: Int, on: Bool) -> Jobs {
        if let i = planned.firstIndex(where: { $0.id == job }) { (planned[i].on, planned[i].mayResume) = (on, !on) }
        return jobs()
    }

    public func run(job: Int) async {
        guard let i = planned.firstIndex(where: { $0.id == job }) else { return }
        _ = send(Outgoing(planned[i].name))
    }

    public func quietHours() -> QuietHours { quiet }

    public func setQuietHours(from: String?, to: String?) -> QuietHours {
        (quiet.from, quiet.to) = (from, to)
        return quiet
    }

    private var demoSettings = ComputerSettings(
        persona: .init(name: "Heron", text: "Helpful, calm, and concise.", isDefault: true, max: 2000),
        general: .init(conversationsExpireAfterDays: 0, readRepliesAloud: false, autoMemory: true),
        usage: .init(
            todayTokens: 1240,
            monthTokens: 18420,
            dailyLimit: 0,
            monthlyLimit: 0,
            level: "Normal",
            days: [.init(day: "2026-12-26", tokens: 1240)],
            models: [.init(model: "Demo model", tokens: 18420)],
            spending: .init(today: 0.0, month: 0.0, dayLimit: nil, monthLimit: nil)
        )
    )

    public func computerSettings() async throws -> ComputerSettings { demoSettings }

    public func evolutionTimeline() async throws -> [EvolutionTimelineItem] { [] }
    public func evolutionProposals() async throws -> EvolutionProposalList { EvolutionProposalList() }
    public func evolutionRevisions() async throws -> [SkillEvolutionRevision] { [] }
    public func evolutionScorecards() async throws -> [SkillEvolutionScorecard] { [] }

    public func debugger(_ request: DebuggerRequest) async throws -> Data {
        switch request {
        case .listRuns: return Data(#"{"runs":[]}"#.utf8)
        case .listEvals: return Data(#"{"evals":[]}"#.utf8)
        default: throw LinkError.refused("Pair a computer to inspect its runs or calibrate a judge.")
        }
    }

    public func saveComputerSettings(_ patch: ComputerSettingsPatch) async throws -> ComputerSettings {
        if let name = patch.name?.trimmingCharacters(in: .whitespacesAndNewlines) {
            guard ComputerSettings.Persona.validName(name) else { throw LinkError.refused("Choose a visible name of 1 to 40 characters.") }
            guard !team.contains(where: { $0.0 != "heron" && $0.1.caseInsensitiveCompare(name) == .orderedSame }) else {
                throw LinkError.refused("Someone on the team already has that name.")
            }
            demoSettings.persona.name = name
            if let i = team.firstIndex(where: { $0.0 == "heron" }) { team[i].1 = name }
        }
        if patch.resetPersonality == true {
            demoSettings.persona.text = "Helpful, calm, and concise."
            demoSettings.persona.isDefault = true
        } else if let text = patch.personality {
            demoSettings.persona.text = text
            demoSettings.persona.isDefault = false
        }
        if let days = patch.conversationsExpireAfterDays {
            demoSettings.general.conversationsExpireAfterDays = days
        }
        if let aloud = patch.readRepliesAloud {
            demoSettings.general.readRepliesAloud = aloud
        }
        if let autoMem = patch.autoMemory {
            demoSettings.general.autoMemory = autoMem
        }
        return demoSettings
    }

    public func askRules() -> AskRules { rules }

    public func add(_ rule: NewRule) -> AskRules {
        switch rule {
        case .offer(let id):
            guard let i = rules.offers.firstIndex(where: { $0.id == id }) else { break }
            let added = rules.offers.remove(at: i)
            rules.rules.append(added.words)
        case .mentions(let word): rules.rules.append("When it mentions \u{201C}\(word)\u{201D}")
        }
        return rules
    }

    public func looks() -> [String: AgentLook] { clothes }
    public func wearCreator(_ look: AgentLook, agent: String, expected: AgentLook) throws -> AgentLook {
        guard clothes[agent] == expected else { throw LinkError.changed }
        clothes[agent] = look
        return look
    }

    public func wear(_ look: AgentLook, agent: String) { clothes[agent] = look }

    public func describe(_ words: String, agent: String, from look: AgentLook) -> Fitting {
        var made = AgentLook.random()
        made.body = look.body
        return Fitting(look: made, note: "The demo has no AI, so this look is a surprise.")
    }

    public func place() -> HeronPlace { home }
    public func settle(in place: HeronPlace) { home = place }

    public func visit() async throws -> VisitRecord { stage }
    public func keepVisit(_ record: VisitRecord) async throws -> VisitRecord {
        stage = VisitRecord.clean(record)
        return stage
    }
    public func replaceFinish(expected: PBRFinish, next: PBRFinish) throws -> VisitRecord {
        guard stage.finish == expected else { throw LinkError.changed }
        stage.finish = next
        return stage
    }
    public func keepVisit(_ record: VisitRecord, change: VisitChange) async throws -> VisitRecord {
        switch change {
        case .travel: stage.visit = VisitCatalog.clean(record.visit)
        case .finish: stage.finish = record.finish
        }
        return stage
    }
    public func feed(_ treat: VisitTreat, at: Double) async throws -> VisitRecord {
        stage.care = stage.care.fed(treat, at: at)
        return stage
    }

    public func imagine(_ words: String, from place: HeronPlace) -> ImaginedPlace {
        var made = place.moved(to: PlaceBook.sceneOrder.filter { $0 != place.scene }.randomElement() ?? place.scene)
        made.things = Array(PlaceBook.thingOrder.shuffled().prefix(2))
        return ImaginedPlace(place: made, note: "The demo has no AI, so this place is a surprise.")
    }

    public func starters() -> [Starter] {
        [Starter(id: "planner", title: "Calm planner", personality: "Calm and organized.", expertise: ["planning"]),
         Starter(id: "researcher", title: "Curious researcher", personality: "Curious and exact.", expertise: ["finding sources"]),
         Starter(id: "writer", title: "Warm writer", personality: "Warm, with a light sense of humour.", expertise: ["writing"])]
    }

    public func drawUp(_ words: String, from draft: BotDraft?) -> DrawnBot {
        var made = draft ?? BotDraft(name: "Robin", title: "New teammate", personality: "Friendly and to the point.")
        made.look = .random()
        return DrawnBot(draft: made, note: "The demo has no AI, so this one is a surprise.")
    }

    public func add(_ bot: BotDraft) throws -> String {
        guard bot.name.lowercased() != "heron", !team.contains(where: { $0.1.caseInsensitiveCompare(bot.name) == .orderedSame }) else {
            throw LinkError.refused("Someone on the team already has that name.")
        }
        let id = "bot-\(team.count)"
        team.append((id, bot.name))
        clothes[id] = bot.look
        return id
    }

    public func teams() -> [TeamChat] { crews }

    public func startTeam(_ job: String, bots: [String]) throws -> String {
        let picked = team.filter { bots.contains($0.0) }
        guard (2...4).contains(picked.count) else { throw LinkError.refused("Pick 2 to 4 bots.") }
        let id = "demo-team-\(crews.count)", roles = [["lead", "reviewer"], ["builder", "researcher"], ["researcher"], ["reviewer"]]
        let members = picked.enumerated().map { i, one in TeamChat.Member(name: one.1, character: one.0, look: clothes[one.0] ?? AgentLook(), roles: roles[i]) }
        crews.insert(TeamChat(sessionId: id, title: job, status: .working, busy: true, turn: 0, members: members), at: 0)
        chats.insert(Transcript(id: id, title: job, messages: [.init(role: "user", content: job)], busy: true, team: true), at: 0)
        var lines = [
            Line(0, "I split it in two. \(members[1].name), will you make the first version? I'll check it."),
            Line(1, "On it. The first version is ready. I kept it short on purpose."),
            Line(0, "Good start, \(members[1].name). The ending needs one clear next step."),
            Line(1, "You're right. I added it."),
        ]
        for i in members.indices.dropFirst(2) { lines.append(Line(i, "I checked it too, and I have nothing to add.")) }
        lines.append(Line(0, "Done! This is the demo, so we made it up. With your own computer paired, we would really do it."))
        talk(id, lines)
        return id
    }

    private struct Line {
        let who: Int, text: String
        init(_ who: Int, _ text: String) { (self.who, self.text) = (who, text) }
    }

    /// They say their lines one after another.
    private func talk(_ id: String, _ lines: [Line]) {
        talks[id]?.cancel()
        talks[id] = Task {
            tell(HeronEvent("session", session: id))
            for line in lines {
                guard let i = crews.firstIndex(where: { $0.id == id }) else { return }
                let me = crews[i].members[line.who]
                (crews[i].turn, crews[i].busy, crews[i].status) = (line.who, true, .working)
                working[id] = (me.character, "Writing to the others")
                var turn = HeronEvent("team_turn", session: id)
                turn.bot = me.name
                tell(turn)
                try? await Task.sleep(for: .seconds(1.6))
                if Task.isCancelled { return }
                tell(HeronEvent("text", session: id, text: line.text))
                try? await Task.sleep(for: .seconds(0.6))
                if Task.isCancelled { return }
                change(id) { $0.messages.append(.init(role: "assistant", content: "**\(me.name)** · \(me.roles.joined(separator: " and ")) · demo\n\n\(line.text)")) }
                var said = HeronEvent("team_said", session: id, text: line.text)
                said.bot = me.name
                tell(said)
                try? await Task.sleep(for: .seconds(1.8))
                if Task.isCancelled { return }
            }
            rest(id, .done)
        }
    }

    private func rest(_ id: String, _ status: TeamChat.Status) {
        if let i = crews.firstIndex(where: { $0.id == id }) { (crews[i].turn, crews[i].busy, crews[i].status) = (nil, false, status) }
        working[id] = nil
        change(id) { $0.busy = false }
        tell(HeronEvent("run_end", session: id))
    }

    /// The one who is called by name answers, and the first one otherwise.
    private func hear(_ text: String, in crew: TeamChat) {
        change(crew.id) { $0.messages.append(.init(role: "user", content: text)); $0.busy = true }
        let who = crew.members.firstIndex { text.lowercased().hasPrefix("@\($0.name.lowercased())") } ?? 0, other = (who + 1) % crew.members.count
        talk(crew.id, [Line(who, "Good point. I changed it. \(crew.members[other].name), does it still fit with yours?"), Line(other, "It does. This is the demo, so that was easy.")])
    }

    public func models() -> ModelMenu {
        ModelMenu(choices: [
            .init(id: "", name: "Claude", company: "Anthropic", model: "", models: ["claude-opus-5-6", "claude-sonnet-5-6", "claude-haiku-5-5"], more: false, ready: true),
            .init(id: "chatgpt", name: "ChatGPT", company: "OpenAI", model: "", models: ["gpt-6.3-astra", "gpt-6-astra"], more: false, ready: true),
            .init(id: "ollama", name: "Ollama", model: "small", models: ["small"], more: true, ready: true),
        ], bots: minds)
    }

    public func models(of account: String) -> [String] { ["small", "medium", "large"] }
    public func switchModel(of bot: String, to pick: ModelPick) { minds[bot] = pick }

    public func offer(_ key: SigningKey) -> Data { Data() }
    public func card(for need: Need) throws -> ApprovalCard { throw LinkError.refused("The demo has nothing to sign.") }
    public func allow(_ card: ApprovalCard, signature: Data) {}
    public func callCard() throws -> CallProof { throw LinkError.refused("The demo has nothing to sign.") }
    public func beginCall(_ proof: CallProof, signature: Data) throws -> String { throw LinkError.refused("The demo has nothing to sign.") }
    public func endCall(_ pass: String) {}

    public func speak(_ text: String, agent: String) -> Data? { DemoVoices.sound(text, voice: chosen[agent]?.id ?? "af_heart") }

    public func voices() -> [Voice] { DemoVoices.all }
    public func chosenVoices() -> [String: Voice] { chosen }
    public func sample(_ voice: Voice) -> Data? { DemoVoices.sound(DemoVoices.sample, voice: voice.id) }
    public func choose(_ voice: Voice, agent: String) -> Voice {
        chosen[agent] = voice
        return voice
    }

    public func voicePacks() -> VoicePacks { VoicePacks(available: false, packs: [], engines: []) }
    public func cloning() -> Cloning { Cloning(available: false, ready: false, agentLink: false) }

    public func answer(_ need: Need, allow: Bool) {
        asks.removeAll { $0.id == need.id }
        let id = need.sessionId
        guard allow else { return say(id, "All right, I left it alone.") }
        Task { await work(id, runs[id], ["Shrinking the pictures", "Checking the pages"], "The pictures are smaller now. The website loads 6 MB less.") }
    }

    public func send(_ message: Outgoing) -> String {
        let agent = message.agent, text = ([message.text] + message.things.map { "[Shared: \($0.name)]" }).joined(separator: "\n")
        if let crew = crews.first(where: { $0.id == message.session }) {
            hear(text, in: crew)
            return crew.id
        }
        let id = message.session ?? "demo-\(UUID().uuidString)"
        if !chats.contains(where: { $0.id == id }) { chats.insert(Transcript(id: id, title: message.text, messages: [], busy: true, team: false), at: 0) }
        change(id) { $0.messages.append(.init(role: "user", content: text)); $0.busy = true }
        working[id] = (agent ?? "heron", "Getting ready")
        let run = UUID()
        runs[id] = run
        if let ask = Self.ask(text) {
            Task { look(id, ask) }
            return id
        }
        let wish = text.hasPrefix(PageWish.start) ? text.dropFirst(PageWish.start.count).prefix { !$0.isNewline } : nil
        Task {
            if let wish {
                try? await Task.sleep(for: .seconds(2))
                guard runs[id] == run else { return }
                draw(String(wish), in: id)
            }
            await work(id, run, ["Reading your notes", "Writing it down"], "This is the demo, so I made this page up. With your own computer paired, I would really do it, and bring you what I made.")
        }
        return id
    }

    /// What the words would have an agent ask of this phone, so each of these can be tried without a computer.
    private static func ask(_ text: String) -> PhoneAsk? {
        let words = Set(text.lowercased().split { !$0.isLetter }.map(String.init))
        var ask = PhoneAsk(id: UUID().uuidString, what: "")
        if !words.isDisjoint(with: ["arrive", "leave"]) {
            (ask.what, ask.title, ask.place, ask.when) = ("place_job", job(in: text), "", words.contains("leave") ? "leaving" : "arriving")
        } else if words.contains("calendar") { ask.what = "calendar" } else if !words.isDisjoint(with: ["reminder", "reminders"]) { ask.what = "reminders" } else if !words.isDisjoint(with: ["near", "nearby", "where"]) { ask.what = "place" } else if words.contains("who") {
            (ask.what, ask.name) = ("person", text)
        } else { return nil }
        return ask
    }

    /// "When I arrive at the office, tell me what is open" is a job to tell what is open.
    private static func job(in text: String) -> String {
        let after = text.split(separator: ",", maxSplits: 1).dropFirst().first?.trimmingCharacters(in: .whitespaces) ?? ""
        return after.isEmpty ? text : after
    }

    private var looking: [String: String] = [:]
    /// The message each conversation works on. One that was stopped, or has a newer message, does nothing more.
    private var runs: [String: UUID] = [:]

    private func look(_ id: String, _ ask: PhoneAsk) {
        tell(HeronEvent("session", session: id))
        looking[ask.id] = id
        var event = HeronEvent("phone_ask")
        event.ask = ask
        tell(event)
    }

    public func report(_ answer: PhoneAnswer) {
        guard answer.state != "asking", let id = looking.removeValue(forKey: answer.id) else { return }
        say(id, answer.text.map { "This is all your computer would have got. In the demo it stays on this phone.\n\n\($0)" } ?? "All right, I'll go on without it.")
    }

    /// Goes through the steps, then says the answer and counts the job.
    private func work(_ id: String, _ run: UUID?, _ steps: [String], _ answer: String) async {
        tell(HeronEvent("session", session: id))
        for step in steps {
            guard runs[id] == run, let who = working[id]?.0 else { return }
            working[id] = (who, step)
            tell(HeronEvent("tool_start", session: id, summary: step))
            try? await Task.sleep(for: .seconds(2.4))
            tell(HeronEvent("tool_end", session: id))
        }
        guard runs[id] == run, let who = working[id]?.0 else { return }
        done.total += 1
        done.byAgent[who, default: 0] += 1
        done.latest.insert(.init(sessionId: id, title: chats.first { $0.id == id }?.title ?? "", agent: who, at: Date.now.timeIntervalSince1970), at: 0)
        say(id, answer)
    }

    public func say(_ said: Said) -> AsyncThrowingStream<HeronEvent, Error> {
        let lines = ["I can start on a job while we talk.", "With your own computer paired, you can ask me anything on a call.", "This is the demo, so I only have a few lines to say."]
        let line = lines[abs(said.text.count) % lines.count]
        let card = CallCard(title: "Trip plan for Lisbon", note: "Made up, to show what a card looks like", facts: ["3 days in all", "Sintra on day 3, by train"], file: .init(name: "lisbon.md", folder: "Trips", bytes: 4_212, modified: Date.now.timeIntervalSince1970 - 5_000))
        keep(said, line, card)
        return AsyncThrowingStream { out in
            var first = HeronEvent("verdict", session: "demo-call")
            first.agentId = said.agent
            out.yield(first)
            out.yield(HeronEvent("text", session: "demo-call", text: line))
            var shown = HeronEvent("call_card", session: "demo-call")
            shown.card = card
            out.yield(shown)
            out.yield(HeronEvent("done", session: "demo-call", text: line))
            out.finish()
        }
    }

    // MARK: Pages

    /// The demo has no AI, so every wish gets the same few lines.
    private func draw(_ wish: String, in session: String) {
        let id = (shelf.keys.max() ?? 0) + 1
        let table = PageTable(columns: [.init("Thing"), .init("Done", "check")], rows: [["This is the demo, so I made these up", "false"], ["Tick me off", "false"], ["Add a line of your own", "false"]])
        shelf[id] = PageReading(artifact: LittlePage(id: id, kind: .tracker, title: String(wish.prefix(40)), sessionId: session), content: table.json)
        tell(HeronEvent("artifact_changed"))
    }

    public func pages() -> [LittlePage] {
        shelf.values.map { one in
            var page = one.artifact
            let boxes = ArtifactBlock.checks(in: one.content).count
            page.ticks = PageTable(one.content)?.ticks ?? (boxes == 0 ? nil : LittlePage.Ticks(done: one.content.components(separatedBy: "- [x] ").count - 1, of: boxes))
            return page
        }
        .sorted { $0.updatedAt > $1.updatedAt }
    }

    public func page(_ id: Int) throws -> PageReading {
        guard let page = shelf[id] else { throw LinkError.refused("That page no longer exists.") }
        return page
    }

    public func change(page id: Int, base: Int, content: String) throws -> Int {
        guard var page = shelf[id] else { throw LinkError.refused("That page no longer exists.") }
        guard base == page.artifact.version else { throw LinkError.changed }
        page.content = content
        page.artifact.version += 1
        page.artifact.updatedAt = Date.now.timeIntervalSince1970
        shelf[id] = page
        return page.artifact.version
    }

    public func keep(page id: Int, _ kept: Bool) { shelf[id]?.artifact.pinned = kept }

    /// The call and its card stay in a conversation, as they do with a real computer.
    private func keep(_ said: Said, _ line: String, _ card: CallCard) {
        let id = "demo-call", show = "card-\(chats.first { $0.id == id }?.messages.count ?? 0)"
        if !chats.contains(where: { $0.id == id }) { chats.insert(Transcript(id: id, title: "A call", messages: [], busy: false, team: false), at: 0) }
        change(id) {
            $0.messages += [
                .init(role: "user", content: said.text),
                .init(role: "assistant", content: nil, toolCalls: [.init(id: show, name: CallCard.tool)]),
                .init(role: "tool", content: card.result, toolCallId: show),
                .init(role: "assistant", content: line),
            ]
        }
    }

    public func stop(_ session: String) {
        if let talk = talks.removeValue(forKey: session) {
            talk.cancel()
            return rest(session, .stopped)
        }
        working[session] = nil
        runs[session] = UUID()
        change(session) { $0.busy = false }
        tell(HeronEvent("run_end", session: session))
    }

    public nonisolated func events(since: Int?) -> AsyncThrowingStream<HeronEvent, Error> {
        AsyncThrowingStream { out in
            let id = UUID()
            Task { await listen(id, out) }
            out.onTermination = { _ in Task { await self.listen(id, nil) } }
        }
    }

    private func listen(_ id: UUID, _ out: AsyncThrowingStream<HeronEvent, Error>.Continuation?) { listeners[id] = out }
    private func tell(_ event: HeronEvent) { for out in listeners.values { out.yield(event) } }

    private func say(_ id: String, _ text: String) {
        working[id] = nil
        change(id) { $0.messages.append(.init(role: "assistant", content: text)); $0.busy = false }
        tell(HeronEvent("done", session: id, text: text))
        tell(HeronEvent("run_end", session: id))
    }

    private func change(_ id: String, _ edit: (inout Transcript) -> Void) {
        if let i = chats.firstIndex(where: { $0.id == id }) { edit(&chats[i]) }
    }
}

// MARK: Session inheritance (demo)

extension DemoLink {
    public func inheritedSessions(all: Bool) async throws -> InheritedSessions {
        let sessions = inheritEnabled ? DemoLink.demoSessions.filter { all || $0.stop.why != "finished" } : []
        return InheritedSessions(enabled: inheritEnabled, days: 14, onLimit: inheritOnLimit, tools: DemoLink.demoTools, sessions: sessions)
    }

    public func setInherit(enabled: Bool?, onLimit: InheritedSessions.OnLimit?) async throws -> InheritSwitch {
        if let enabled { inheritEnabled = enabled }
        if let onLimit { inheritOnLimit = onLimit }
        return InheritSwitch(enabled: inheritEnabled, onLimit: inheritOnLimit)
    }

    public func continueInherited(key: String, account: String?, copy: Bool) async throws -> ContinuedSession {
        guard inheritEnabled else { throw LinkError.refused("Session inheritance is off.") }
        guard let session = DemoLink.demoSessions.first(where: { $0.key == key }) else {
            throw LinkError.refused("That session is no longer on this computer.")
        }
        guard session.canContinue else { throw LinkError.refused("That session can't be continued.") }
        let id = "demo-inherit-\(key.replacingOccurrences(of: ":", with: "-"))"
        if !chats.contains(where: { $0.id == id }) {
            chats.insert(Transcript(id: id, title: "↪ \(session.title)", messages: [
                .init(role: "user", content: "Continue \(session.title)."),
                .init(role: "assistant", content: "I'll go on from where \(session.tool) stopped."),
            ], busy: false, team: false), at: 0)
        }
        _ = (account, copy)
        return ContinuedSession(sessionId: id, account: "Demo")
    }

    private static let demoTools: [InheritedSessions.Tool] = [
        .init(id: "claude", name: "Claude Code", present: true, readable: true),
        .init(id: "codex", name: "Codex", present: true, readable: true),
        .init(id: "cursor", name: "Cursor", present: true, readable: true),
        .init(id: "opencode", name: "OpenCode", present: true, readable: true),
        .init(id: "kilo", name: "Kilo Code", present: false, readable: true),
        .init(id: "cline", name: "Cline", present: true, readable: true),
    ]

    private static let demoSessions: [InheritedSession] = [
        InheritedSession(key: "claude:1", tool: "Claude Code", title: "Fix the login", folder: "/Users/sam/site", branch: "login", model: "opus", stop: .init(why: "limited", resetsAt: 1_795_003_200, detail: "limit"), lastActivity: 1_795_000_000),
        InheritedSession(key: "codex:2", tool: "Codex", title: "Write the tests", folder: "/Users/sam/site", branch: "tests", model: "gpt", stop: .init(why: "interrupted", resetsAt: nil, detail: nil), lastActivity: 1_794_000_000),
        InheritedSession(key: "cursor:3", tool: "Cursor", title: "Polish the lake", folder: "/Users/sam/heron", branch: "ui", model: "", stop: .init(why: "finished", resetsAt: nil, detail: nil), lastActivity: 1_793_000_000),
        InheritedSession(key: "cline:4", tool: "Cline", title: "Still working", folder: "", branch: "", model: "", stop: .init(why: "running", resetsAt: nil, detail: nil), lastActivity: 1_795_100_000),
    ]
}
