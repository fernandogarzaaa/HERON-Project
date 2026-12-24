import Foundation

/// A made-up computer, to try the app without one. Nothing leaves the phone.
public actor DemoLink: HeronLink {
    private var asks: [Need] = [
        Need(kind: .live("demo-1"), tool: "write_file", summary: "notes/thursday-review.md", detail: "# Thursday's review\n\nMoved to 2:00. Show the dark mode first.", sessionId: "demo-review", phoneMayAllow: true),
        Need(kind: .live("demo-2"), tool: "shell", summary: "npm install sharp", detail: "In the website project", tainted: true, sessionId: "demo-pictures", phoneMayAllow: false),
    ]
    private var chats: [Transcript] = [
        Transcript(id: "demo-review", title: "Move Thursday's review", messages: [
            .init(role: "user", content: "Write down that Thursday's review moved to 2:00."),
            .init(role: "assistant", content: "I have the note ready. It needs your yes before I save it."),
        ], busy: true, team: false),
        Transcript(id: "demo-pictures", title: "Make the pictures smaller", messages: [.init(role: "user", content: "Make the pictures on the website smaller.")], busy: true, team: false),
        Transcript(id: "demo-dark", title: "Check the dark mode", messages: [.init(role: "user", content: "Check every page in dark mode.")], busy: true, team: false),
    ]
    private var listeners: [UUID: AsyncThrowingStream<HeronEvent, Error>.Continuation] = [:]

    public init() {}

    public func hello() -> Hello { Hello(computer: "Demo computer", hosts: [], ready: true) }

    public func notify(at address: PushAddress?) {}

    public func today() -> Today {
        let ten = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: .now)
        return Today(events: [.init(title: "Design review", start: ten?.timeIntervalSince1970)], dueTasks: [.init(id: 1, title: "Send the invoice", overdue: false)], newMail: 3)
    }

    public func workers() -> [Worker] {
        func one(_ id: String, _ name: String, _ sid: String, _ detail: String, waits: Bool) -> Worker {
            Worker(id: id, name: name, state: waits ? .waiting : .working, saved: true, sessionId: sid, tool: nil, detail: detail)
        }
        return [
            one("heron", "Heron", "demo-review", "notes/thursday-review.md", waits: asks.contains { $0.sessionId == "demo-review" }),
            one("willow", "Willow", "demo-pictures", "npm install sharp", waits: asks.contains { $0.sessionId == "demo-pictures" }),
            one("reed", "Reed", "demo-dark", "Looking at the settings page", waits: false),
        ]
    }

    public func conversations() -> [Conversation] { chats.map { Conversation(id: $0.id, title: $0.title, updatedAt: Date.now.timeIntervalSince1970) } }

    public func transcript(_ id: String) throws -> Transcript {
        guard let chat = chats.first(where: { $0.id == id }) else { throw LinkError.refused("That conversation no longer exists.") }
        return chat
    }

    public func needs() -> [Need] { asks }

    public func answer(_ need: Need, allow: Bool) {
        asks.removeAll { $0.id == need.id }
        say(need.sessionId, allow ? "Done. I saved it." : "All right, I left it alone.")
    }

    public func send(_ text: String, session: String?, agent: String?) -> String {
        let id = session ?? "demo-\(UUID().uuidString)"
        if !chats.contains(where: { $0.id == id }) { chats.insert(Transcript(id: id, title: text, messages: [], busy: true, team: false), at: 0) }
        change(id) { $0.messages.append(.init(role: "user", content: text)); $0.busy = true }
        tell(HeronEvent("session", session: id))
        Task {
            try? await Task.sleep(for: .seconds(0.8))
            let answer = "This is the demo, so nothing really happens. With your own computer paired, I would start on this now and tell you when it is done."
            for word in answer.split(separator: " ") {
                tell(HeronEvent("text", session: id, text: word + " "))
                try? await Task.sleep(for: .seconds(0.05))
            }
            say(id, answer)
        }
        return id
    }

    public func stop(_ session: String) {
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
        change(id) { $0.messages.append(.init(role: "assistant", content: text)); $0.busy = false }
        tell(HeronEvent("done", session: id, text: text))
        tell(HeronEvent("run_end", session: id))
    }

    private func change(_ id: String, _ edit: (inout Transcript) -> Void) {
        if let i = chats.firstIndex(where: { $0.id == id }) { edit(&chats[i]) }
    }
}
