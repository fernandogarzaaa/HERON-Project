import Foundation
import Observation
import HeronCore
import HeronInspector

/// The Jobs page: ready-made jobs, and jobs and bots that are sent or received as files.
@MainActor
@Observable
public final class JobsStore {
    /// A file on its way out. The owner reads and changes all of it before it is saved.
    public struct Outgoing: Sendable, Equatable {
        public var thing: SharedThing
        public var removed: [SharedDraft.Removed]
        public var lookAt: [String]
        /// More was taken out of what the owner typed, so they look at it once more.
        public var again = false
        /// The bot's id and the jobs that go with it. Nil for a job.
        public var bot: String?
        public var jobs: [String] = []
        /// What a bot is good at, as the owner types it.
        public var expertise: String

        init(_ draft: SharedDraft, bot: String? = nil, jobs: [String] = []) {
            thing = draft.file
            removed = draft.removed
            lookAt = draft.lookAt ?? []
            self.bot = bot
            self.jobs = jobs
            expertise = draft.file.bot?.expertise.joined(separator: ", ") ?? ""
        }

        /// The thing with the typed list in it.
        var edited: SharedThing {
            var out = thing
            out.bot?.expertise = expertise.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            return out
        }
    }

    /// A file from someone else, before anything of it is kept.
    public struct Incoming: Sendable, Equatable {
        public let text: String
        public let arrival: SharedArrival
        /// The name is taken here, so the bot needs another one.
        public var needsName = false
        public var newName = ""
    }

    /// The largest file the core reads.
    static let maxFile = 131_072

    public private(set) var jobs: SharedJobs?
    public private(set) var loadState: LoadState = .idle
    public private(set) var error: String?
    /// What came of the last thing the owner did.
    public private(set) var note: String?
    public var outgoing: Outgoing?
    public var incoming: Incoming?
    public private(set) var isBusy = false

    private let client: any CoreClientProtocol

    /// The panel that chooses a job's file is open.
    public var choosesFile = false

    public init(client: any CoreClientProtocol) { self.client = client }

    /// Every job here, the owner's own first: what can go with a bot.
    public var all: [SharedRow] { jobs.map { $0.files + $0.shown + $0.ready } ?? [] }

    public func load() async {
        if jobs == nil { loadState = .loading }
        do {
            jobs = try await client.sharedJobs()
            loadState = .loaded
        } catch {
            if jobs == nil { loadState = .after(error) } else if !calledOff(error) { self.error = describe(error) }
        }
    }

    /// Starts a job, and answers with its conversation.
    public func run(_ row: SharedRow, values: [String: String], policy: JobModelPolicy? = nil) async -> String? {
        var session: String?
        await busy { session = try await self.client.startJob(key: row.key, values: values, policy: policy) }
        return session
    }

    public func remove(_ row: SharedRow) async {
        guard let id = row.fileID else { return }
        await busy { self.jobs = try await self.client.sharedJobs(.remove(id: id)) }
    }

    // MARK: Sending

    public func share(_ row: SharedRow) async {
        await busy {
            self.outgoing = Outgoing(try await self.client.sharedDraft(.draftJob(key: row.key)))
        }
    }

    /// Choosing other jobs starts the draft again.
    public func share(bot id: String, jobs: [String] = []) async {
        await busy {
            self.outgoing = Outgoing(try await self.client.sharedDraft(.draftBot(id: id, jobs: jobs)), bot: id, jobs: jobs)
        }
    }

    public func toggle(_ row: SharedRow) async {
        guard let out = outgoing, let bot = out.bot else { return }
        await share(bot: bot, jobs: out.jobs.contains(row.key) ? out.jobs.filter { $0 != row.key } : out.jobs + [row.key])
    }

    /// The file to save. Nil when it could not be made, or when the owner has to look at it once more.
    public func pack() async -> SharedFile? {
        guard let out = outgoing else { return nil }
        var ready: SharedFile?
        await busy {
            let file = try await self.client.packShared(out.edited)
            guard file.changed else { ready = file; return }
            var next = Outgoing(SharedDraft(file: file.file, removed: file.removed, lookAt: nil), bot: out.bot, jobs: out.jobs)
            next.again = true
            self.outgoing = next
        }
        return ready
    }

    public func saved(as name: String) {
        outgoing = nil
        note = "Saved as \(name). Send it to anyone who has Heron. They see every step before they add it."
    }

    public func couldNotSave(_ error: Error) { self.error = "The file was not saved. \(describe(error))" }

    // MARK: Receiving

    public func open(_ url: URL) async {
        await busy {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= Self.maxFile else { throw CoreError.failed("This file is too big to be a job or a bot.") }
            guard let text = String(data: try Data(contentsOf: url), encoding: .utf8) else { throw CoreError.failed("This is not a job or a bot from Heron.") }
            switch try await self.client.readShared(text) {
            case let .arrival(arrival): self.incoming = Incoming(text: text, arrival: arrival)
            case let .automation(name): self.error = "“\(name)” is an automation, not a job. Import it on the Schedules page."
            }
        }
    }

    /// Keeps what is on screen. False when it was not added.
    public func add() async -> Bool {
        guard let new = incoming else { return false }
        let name = new.newName.trimmingCharacters(in: .whitespacesAndNewlines)
        var added = false
        await busy {
            do {
                _ = try await self.client.shared(.add(text: new.text, check: new.arrival.check, name: name.isEmpty ? nil : name))
                added = true
            } catch let refusal as CoreError {
                if case .nameTaken = refusal { self.incoming?.needsName = true }
                throw refusal
            }
        }
        guard added else { return false }
        incoming = nil
        let known = name.isEmpty ? new.arrival.file.name : name
        note = new.arrival.file.isBot ? "\(known) is added. You find it on the Agents page." : "“\(new.arrival.file.name)” is added."
        if new.arrival.isRevision {
            note = "Saved an inactive copy of “\(known)”. Your earlier jobs and their settings are unchanged."
        }
        await load()
        return true
    }

    /// Takes away what an earlier try left on screen.
    public func clearError() { error = nil }

    private func busy(_ work: @MainActor () async throws -> Void) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        error = nil
        note = nil
        do { try await work() } catch { self.error = describe(error) }
    }

    // MARK: Words

    public static func removedLine(_ removed: [SharedDraft.Removed]) -> String? {
        guard !removed.isEmpty else { return nil }
        return "Taken out: " + removed.map { "\($0.count) \($0.what)\($0.count == 1 ? "" : $0.what.hasSuffix("s") ? "es" : "s")" }.joined(separator: ", ") + "."
    }

    /// Who does a step, and whether it waits for a yes. Nil when there is nothing to say.
    public static func stepNote(_ step: ShownStep) -> String? {
        let how: String? = switch step.how {
        case .connected: "in a connected app"
        case .browser: "in Heron's browser"
        case .app: "you do this in the app"
        case .you: "you do this"
        case .files, .heron: nil
        }
        let line = [how, step.asks && !isOwners(step) ? "asks you first" : nil].compactMap { $0 }.joined(separator: ", ")
        return line.isEmpty ? nil : line
    }

    /// A step the owner does by hand.
    public static func isOwners(_ step: ShownStep) -> Bool { step.how == .you || step.how == .app }

    public static let allowsNothing = "Adding it allows nothing. Heron asks before every change, command and message, and before it first looks in your memories, mail or other folders. It can't set up work for later."
    public static let borrowedChat = "This conversation follows something from someone else. Heron asks before every change, command and message."
}
