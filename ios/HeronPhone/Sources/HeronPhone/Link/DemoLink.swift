import Foundation
import HeronAvatar

/// A made-up computer, to try the app without one. Nothing leaves the phone.
public actor DemoLink: HeronLink {
    private var asks: [Need] = [
        Need(kind: .live("demo-1"), tool: "write_file", summary: "site/pictures.md", detail: "cover.jpg   4.1 MB to 380 KB\nteam.jpg    2.8 MB to 240 KB", sessionId: "demo-pictures", phoneMayAllow: true),
    ]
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
    private var listeners: [UUID: AsyncThrowingStream<HeronEvent, Error>.Continuation] = [:]

    public init() {
        func look(_ body: String, _ color: String, _ outfit: String, _ hat: String = "none", _ glasses: String = "none") -> AgentLook {
            var look = AgentLook()
            (look.body, look.color, look.outfit, look.hat, look.glasses, look.wear) = (body, color, outfit, hat, glasses, "none")
            return look
        }
        clothes = ["heron": AgentLook(), "willow": look("fox", "clay", "lagoon", "headphones"), "mango": look("robot", "sky", "clay"), "reed": look("frog", "reed", "rose", "none", "round")]
    }

    public func hello() -> Hello { Hello(computer: "Demo computer", hosts: [], ready: true) }

    public func notify(at address: PushAddress?) {}

    public func today() -> Today {
        let ten = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: .now)
        return Today(events: [.init(title: "Design review", start: ten?.timeIntervalSince1970)], dueTasks: [.init(id: 1, title: "Write the invoice", overdue: false)], newMail: 3)
    }

    public func workers() -> [Worker] {
        [("heron", "Heron"), ("willow", "Willow"), ("mango", "Mango"), ("reed", "Reed")].map { id, name in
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
    public func looks() -> [String: AgentLook] { clothes }
    public func wear(_ look: AgentLook, agent: String) { clothes[agent] = look }

    public func describe(_ words: String, agent: String, from look: AgentLook) -> Fitting {
        var made = AgentLook.random()
        made.body = look.body
        return Fitting(look: made, note: "The demo has no AI, so this look is a surprise.")
    }

    public func offer(_ key: SigningKey) {}
    public func card(for need: Need) throws -> ApprovalCard { throw LinkError.refused("The demo has nothing to sign.") }
    public func allow(_ card: ApprovalCard, signature: Data) {}

    public func speak(_ text: String, agent: String) -> Data? { DemoVoices.sound(text, voice: DemoVoices.first[agent] ?? "af_heart") }

    public func answer(_ need: Need, allow: Bool) {
        asks.removeAll { $0.id == need.id }
        let id = need.sessionId
        guard allow else { return say(id, "All right, I left it alone.") }
        Task { await work(id, ["Shrinking the pictures", "Checking the pages"], "The pictures are smaller now. The website loads 6 MB less.") }
    }

    public func send(_ text: String, session: String?, agent: String?) -> String {
        let id = session ?? "demo-\(UUID().uuidString)"
        if !chats.contains(where: { $0.id == id }) { chats.insert(Transcript(id: id, title: text, messages: [], busy: true, team: false), at: 0) }
        change(id) { $0.messages.append(.init(role: "user", content: text)); $0.busy = true }
        working[id] = (agent ?? "heron", "Getting ready")
        let wish = text.hasPrefix(PageWish.start) ? text.dropFirst(PageWish.start.count).prefix { !$0.isNewline } : nil
        Task {
            if let wish {
                try? await Task.sleep(for: .seconds(2))
                draw(String(wish), in: id)
            }
            await work(id, ["Reading your notes", "Writing it down"], "This is the demo, so I made this page up. With your own computer paired, I would really do it, and bring you what I made.")
        }
        return id
    }

    /// Goes through the steps, then says the answer and counts the job.
    private func work(_ id: String, _ steps: [String], _ answer: String) async {
        tell(HeronEvent("session", session: id))
        for step in steps {
            guard let who = working[id]?.0 else { return }
            working[id] = (who, step)
            tell(HeronEvent("tool_start", session: id, summary: step))
            try? await Task.sleep(for: .seconds(2.4))
            tell(HeronEvent("tool_end", session: id))
        }
        guard let who = working[id]?.0 else { return }
        done.total += 1
        done.byAgent[who, default: 0] += 1
        done.latest.insert(.init(sessionId: id, title: chats.first { $0.id == id }?.title ?? "", agent: who, at: Date.now.timeIntervalSince1970), at: 0)
        say(id, answer)
    }

    public func say(_ said: Said) -> AsyncThrowingStream<HeronEvent, Error> {
        let lines = ["I can start on a job while we talk.", "With your own computer paired, you can ask me anything on a call.", "This is the demo, so I only have a few lines to say."]
        let line = lines[abs(said.text.count) % lines.count]
        return AsyncThrowingStream { out in
            var first = HeronEvent("verdict", session: "demo-call")
            first.agentId = said.agent
            out.yield(first)
            out.yield(HeronEvent("text", session: "demo-call", text: line))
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

    public func stop(_ session: String) {
        working[session] = nil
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
