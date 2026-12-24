import Foundation
import HeronPush
import Observation

/// What the screens show: the paired computers, and what is going on at the chosen one.
@MainActor
@Observable
public final class PhoneModel {
    public enum Status: Equatable, Sendable { case connecting, awake, away(String), notPaired(String) }

    /// A reply as it comes in, before the computer has saved it.
    public struct Live: Equatable, Sendable { public var text = ""; public var doing: String? }

    /// The id of the made-up computer.
    public static let demoID = "demo"

    public private(set) var computers: [Computer] = []
    /// The chosen computer's id. Nil before anything is paired.
    public private(set) var chosen: String?
    public private(set) var status = Status.connecting

    public private(set) var today = Today()
    public private(set) var workers: [Worker] = []
    public private(set) var conversations: [Conversation] = []
    public private(set) var needs: [Need] = []
    /// The needs being answered right now.
    public private(set) var answering: Set<String> = []

    /// The open conversation. Nil is a new one.
    public private(set) var openID: String?
    public private(set) var transcript: Transcript?
    /// What was just typed, until the computer has it.
    public private(set) var sending: String?
    public private(set) var live: [String: Live] = [:]
    /// What went wrong last, for the screen to say.
    public var problem: String?

    @ObservationIgnored private let vault: any ComputerVault
    @ObservationIgnored private let connect: @Sendable (Computer) -> any HeronLink
    @ObservationIgnored private var link: (any HeronLink)?
    @ObservationIgnored private var listening: Task<Void, Never>?
    @ObservationIgnored private var lastSeq: Int?

    /// Where the chosen computer's notifications go through. Nil when it sends none.
    public private(set) var pushRelay: URL?
    /// This phone's push token, once the owner allowed notifications.
    public var pushToken: String? { didSet { Task { await enrol() } } }
    @ObservationIgnored private let pushKeys: any PushKeys
    @ObservationIgnored private let register: @Sendable (URL, String) async throws -> String
    /// The computers that know how to notify this phone, since the app started.
    @ObservationIgnored private var enrolled: Set<String> = []

    public init(vault: any ComputerVault = KeychainVault(), pushKeys: any PushKeys = KeychainPushKeys(), register: @escaping @Sendable (URL, String) async throws -> String = PushRelay.register,
                connect: @escaping @Sendable (Computer) -> any HeronLink = { ComputerLink($0) }) {
        (self.vault, self.pushKeys, self.register, self.connect) = (vault, pushKeys, register, connect)
        do { computers = try vault.load() } catch { problem = Self.describe(error) }
        if let first = computers.first { choose(first.id) }
    }

    public var isDemo: Bool { chosen == Self.demoID }
    public var computerName: String { isDemo ? "Demo computer" : computers.first { $0.id == chosen }?.name ?? "" }
    public var busy: Bool { workers.contains(where: \.isBusy) }

    /// What went wrong, in words for the owner.
    static func describe(_ error: Error) -> String { (error as? LocalizedError)?.errorDescription ?? "Something went wrong. Try again." }

    // MARK: Computers

    public func pair(_ code: PairLink, phoneName: String) async throws {
        try keep(try await ComputerLink.pair(code, phoneName: phoneName))
    }

    /// Save a newly paired computer and switch to it. One paired again replaces its old self.
    func keep(_ made: Computer) throws {
        let list = [made] + computers.filter { $0.fingerprint != made.fingerprint }
        try vault.save(list)
        computers = list
        choose(made.id)
    }

    public func choose(_ id: String) {
        pause()
        // The chosen computer goes first, because the app opens the first one next time.
        if let i = computers.firstIndex(where: { $0.id == id }), i > 0 {
            computers.insert(computers.remove(at: i), at: 0)
            try? vault.save(computers)
        }
        chosen = id
        link = id == Self.demoID ? DemoLink() : computers.first { $0.id == id }.map(connect)
        (status, today, workers, conversations, needs, answering) = (.connecting, Today(), [], [], [], [])
        (openID, transcript, sending, live, lastSeq, pushRelay) = (nil, nil, nil, [:], nil, nil)
    }

    /// Forget a computer here. The computer still lists this phone until it is removed there too.
    public func forget(_ id: String) {
        let left = computers.filter { $0.id != id }
        let old = computers.first { $0.id == id }.map(connect)
        if id != Self.demoID {
            do { try vault.save(left) } catch {
                problem = Self.describe(error)
                return
            }
            computers = left
            pushKeys.forget(id)
            enrolled.remove(id)
            // Without this it would go on sending what this phone can no longer read.
            Task { try? await old?.notify(at: nil) }
        }
        guard chosen == id else { return }
        if let next = left.first { choose(next.id); resume() } else {
            pause()
            (chosen, link) = (nil, nil)
        }
    }

    // MARK: Staying in touch

    /// Follow the computer while the app is open.
    public func resume() {
        guard listening == nil, let link else { return }
        listening = Task { [weak self] in
            var wait = 1.0
            while !Task.isCancelled {
                guard let self else { return }
                if await self.follow(link) { wait = 1 }
                if case .notPaired = self.status { return }
                try? await Task.sleep(for: .seconds(wait))
                wait = min(wait * 2, 30)
            }
        }
    }

    /// The app is out of sight: hang up. The computer goes on working.
    public func pause() {
        listening?.cancel()
        listening = nil
    }

    public func retry() {
        pause()
        status = .connecting
        resume()
    }

    /// One connection, from hello to its end. True when the computer answered.
    private func follow(_ link: any HeronLink) async -> Bool {
        var reached = false
        do {
            let hello = try await link.hello()
            guard !Task.isCancelled else { return true }
            reached = true
            note(hello)
            // Listening first, so nothing that happens while the rest loads is missed.
            let events = link.events(since: lastSeq)
            await refresh()
            status = .awake
            pushRelay = hello.pushRelay
            Task { await enrol() }
            for try await event in events { await take(event) }
        } catch {
            if Task.isCancelled { return reached }
            if case LinkError.notPaired(let why) = error { status = .notPaired(why) } else { status = .away(Self.describe(error)) }
        }
        return reached
    }

    /// The computer's name and addresses may have changed.
    private func note(_ hello: Hello) {
        guard let i = computers.firstIndex(where: { $0.id == chosen }) else { return }
        var list = computers
        list[i].name = hello.computer
        let hosts = hello.hosts.filter(PairLink.isHost)
        // Old addresses stay behind the new ones: one of them may be the way in from another network.
        list[i].hosts = Array((hosts + list[i].hosts.filter { !hosts.contains($0) }).prefix(12))
        guard list != computers else { return }
        do { try vault.save(list); computers = list } catch { problem = Self.describe(error) }
    }

    /// Tell the chosen computer how to notify this phone. When it fails, the next connection tries again.
    private func enrol() async {
        guard let id = chosen, let link, let relay = pushRelay, let token = pushToken, enrolled.insert(id).inserted else { return }
        do {
            let key = try pushKeys.key(for: id)
            try await link.notify(at: PushAddress(address: try await register(relay, token), key: key))
        } catch { enrolled.remove(id) }
    }

    /// Go to what a tapped notification is about. False when its computer is no longer paired.
    public func open(_ target: PushTarget) async -> Bool {
        guard computers.contains(where: { $0.id == target.computer }) else { return false }
        if chosen != target.computer { choose(target.computer) }
        resume()
        if let session = target.session { await open(session) }
        return true
    }

    public func refresh() async {
        guard let link else { return }
        async let today = try? link.today()
        async let workers = try? link.workers()
        async let conversations = try? link.conversations()
        async let needs = try? link.needs()
        let got = await (today, workers, conversations, needs)
        guard isCurrent(link) else { return }
        if let v = got.0 { self.today = v }
        if let v = got.1 { self.workers = v }
        if let v = got.2 { self.conversations = v }
        if let v = got.3 { self.needs = v }
        if let openID { await load(openID) }
    }

    /// The answer to a question is dropped when another computer was chosen meanwhile.
    private func isCurrent(_ asked: any HeronLink) -> Bool { link.map { ObjectIdentifier($0 as AnyObject) } == ObjectIdentifier(asked as AnyObject) }

    private func load(_ id: String) async {
        guard let link else { return }
        do {
            let read = try await link.transcript(id)
            guard isCurrent(link), openID == id else { return }
            transcript = read
            if !read.busy { live[id] = nil }
        } catch { if openID == id, isCurrent(link) { problem = Self.describe(error) } }
    }

    private func loadNeeds() async {
        guard let link, let now = try? await link.needs(), isCurrent(link) else { return }
        needs = now
    }

    private func loadWorkers() async {
        guard let link, let now = try? await link.workers(), isCurrent(link) else { return }
        workers = now
    }

    func take(_ event: HeronEvent) async {
        if let seq = event.seq { lastSeq = seq }
        let id = event.sessionId ?? ""
        switch event.type {
        case "session":
            live[id] = Live()
            if transcript?.id == id { transcript?.busy = true }
            await loadWorkers()
        case "text":
            live[id, default: Live()].text += event.text ?? ""
            live[id]?.doing = nil
        case "tool_start":
            live[id, default: Live()].doing = event.summary ?? event.name
            await loadWorkers()
        case "tool_end": live[id]?.doing = nil
        case "approval", "approval_resolved", "approval_parked":
            await loadNeeds()
            await loadWorkers()
        case "error":
            if id == openID { problem = event.message ?? "Heron could not finish this reply." }
        case "run_end":
            if id == openID { await load(id) }
            live[id] = nil
            if let link, let list = try? await link.conversations(), isCurrent(link) { conversations = list }
            await loadNeeds()
            await loadWorkers()
        case "resync":
            // The phone missed something, so what it was following is read again.
            live = [:]
            lastSeq = nil
            await refresh()
        default: break
        }
    }

    // MARK: Talking

    public func open(_ id: String?) async {
        (openID, transcript, sending) = (id, nil, nil)
        if let id { await load(id) }
    }

    /// Send what was typed to the open conversation, or start a new one with it. False when it did not go out.
    @discardableResult
    public func send(_ words: String) async -> Bool {
        let asked = chosen
        do { return try await deliver(words, to: nil) } catch {
            if chosen == asked { problem = Self.describe(error) }
            return false
        }
    }

    private func deliver(_ words: String, to agent: String?) async throws -> Bool {
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, sending == nil, let link else { return false }
        let from = openID
        sending = text
        defer { sending = nil }
        let id = try await link.send(text, session: from, agent: agent)
        if isCurrent(link), openID == from {
            openID = id
            await load(id)
        }
        return true
    }

    /// Give the computer something to do in a conversation of its own.
    public func give(_ job: String, to agent: String?) async throws -> Bool {
        await open(nil)
        return try await deliver(job, to: agent)
    }

    public func stop() async {
        guard let link, let openID else { return }
        do { try await link.stop(openID) } catch { problem = Self.describe(error) }
    }

    // MARK: Answering

    /// Answer something Heron stopped at. Saying yes needs the owner's face, finger or passcode first;
    /// `confirm` asks for it.
    public func answer(_ need: Need, allow: Bool, confirm: () async -> Bool) async {
        guard let link, !answering.contains(need.id), !allow || need.phoneMayAllow else { return }
        answering.insert(need.id)
        defer { answering.remove(need.id) }
        if allow {
            guard await confirm() else { return }
        }
        do {
            try await link.answer(need, allow: allow)
            if isCurrent(link) { needs.removeAll { $0.id == need.id } }
        } catch { if isCurrent(link) { problem = Self.describe(error) } }
        await loadNeeds()
    }

    /// The agent behind a need, by name.
    public func who(_ need: Need) -> String { workers.first { $0.sessionId == need.sessionId }?.name ?? "Heron" }

    /// The part of the reply coming in that isn't in the open conversation yet. The computer saves a
    /// reply step by step, so a conversation opened halfway already holds the first of it.
    public var incoming: String? {
        guard let openID, var text = live[openID]?.text else { return nil }
        let saved = transcript?.messages ?? []
        let since = saved.lastIndex { $0.role == "user" }.map { $0 + 1 } ?? 0
        for message in saved[since...] where message.role == "assistant" {
            if let said = message.content, !said.isEmpty, let there = text.range(of: said) { text.removeSubrange(there) }
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    public func title(of session: String?) -> String? {
        conversations.first { $0.id == session }.map(\.title).flatMap { $0.isEmpty ? nil : $0 }
    }
}
