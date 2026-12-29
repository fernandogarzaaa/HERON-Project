import Foundation
import HeronInspector

// Ready-made jobs, and jobs and bots as files to share (docs/features/share.md, `src/share.rs`).

/// A request about jobs and shared files, with the route it takes.
public enum SharedRequest: Sendable, Equatable {
    case list
    case run(key: String, values: [String: String])
    case policyRun(key: String, values: [String: String], policy: JobModelPolicy)
    case modelReview(schedule: Int?)
    case setModelPolicy(schedule: Int, expected: JobModelPolicy, policy: JobModelPolicy)
    /// What would go in a file for a job. Nothing is written.
    case draftJob(key: String)
    /// The same for a bot, with these jobs of the owner's.
    case draftBot(id: String, jobs: [String])
    /// The file, from what the owner left of the draft.
    case pack(SharedThing)
    /// Everything in a file from someone else. Nothing is kept.
    case read(text: String)
    /// Keeps it. `check` is the one `read` answered, so what is added is what was shown.
    case add(text: String, check: String, name: String?)
    case remove(id: String)

    var query: [URLQueryItem] {
        guard case let .modelReview(.some(id)) = self else { return [] }
        return [URLQueryItem(name: "schedule", value: String(id))]
    }

    var wire: (method: String, path: String, body: IntelligenceJSON?) {
        switch self {
        case .list: return ("GET", "/shared", nil)
        case let .run(key, values): return ("POST", "/shared/run", .object(["key": .string(key), "values": .object(values.mapValues { .string($0) })]))
        case let .policyRun(key, values, policy):
            return ("POST", "/shared/run-with-policy", .object(["key": .string(key), "values": .object(values.mapValues { .string($0) }), "model_policy": .string(policy.rawValue)]))
        case .modelReview: return ("GET", "/model-policy", nil)
        case let .setModelPolicy(id, expected, policy):
            return ("POST", "/schedules/\(id)/model-policy", .object(["expected": .string(expected.rawValue), "policy": .string(policy.rawValue)]))
        case let .draftJob(key): return ("POST", "/shared/draft", .object(["job": .string(key)]))
        case let .draftBot(id, jobs): return ("POST", "/shared/draft", .object(["bot": .string(id), "jobs": .array(jobs.map { .string($0) })]))
        case let .pack(thing): return ("POST", "/shared/pack", .object(["file": thing.json]))
        case let .read(text): return ("POST", "/shared/read", .object(["text": .string(text)]))
        case let .add(text, check, name):
            var body: [String: IntelligenceJSON] = ["text": .string(text), "check": .string(check)]
            if let name { body["name"] = .string(name) }
            return ("POST", "/shared/add", .object(body))
        case let .remove(id): return ("DELETE", "/shared/jobs/\(id)", nil)
        }
    }
}

/// A job: steps Heron follows, with the values it needs.
public struct SharedJob: Sendable, Equatable, Decodable {
    public var name: String
    public var about: String
    public var steps: [ShownStep]
    /// One that `changes` is asked for each time and may stay empty. Any other is asked once and remembered.
    public var inputs: [ShownInput]
    public var rules: String

    public init(name: String, about: String = "", steps: [ShownStep], inputs: [ShownInput] = [], rules: String = "") {
        self.name = name
        self.about = about
        self.steps = steps
        self.inputs = inputs
        self.rules = rules
    }

    var json: IntelligenceJSON {
        guard case .object(var all) = ShownPlan(steps: steps, inputs: inputs, rules: rules).json else { return .null }
        all["name"] = .string(name)
        all["about"] = .string(about)
        return .object(all)
    }
}

/// A bot as a file carries it: its character, look and voice, and the jobs sent with it. Never its account, model,
/// permissions or memories.
public struct SharedBot: Sendable, Equatable, Decodable {
    public var name: String
    public var title: String
    public var personality: String
    public var expertise: [String]
    public var instructions: String
    /// Kept as they came, so a hat this app doesn't know survives.
    public var look: IntelligenceJSON
    public var voice: IntelligenceJSON?
    public var jobs: [SharedJob]

    var json: IntelligenceJSON {
        .object([
            "name": .string(name), "title": .string(title), "personality": .string(personality),
            "expertise": .array(expertise.map { .string($0) }), "instructions": .string(instructions),
            "look": look, "voice": voice ?? .null, "jobs": .array(jobs.map(\.json)),
        ])
    }
}

/// What one file holds.
public struct SharedThing: Sendable, Equatable, Decodable {
    public enum Kind: Sendable, Equatable { case job(SharedJob), bot(SharedBot) }

    public var kind: Kind
    var format: Int

    public init(_ kind: Kind, format: Int = 1) {
        self.kind = kind
        self.format = format
    }

    private enum CodingKeys: String, CodingKey { case heron, format, job, bot }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decode(Int.self, forKey: .format)
        switch try c.decode(String.self, forKey: .heron) {
        case "job": kind = .job(try c.decode(SharedJob.self, forKey: .job))
        case "bot": kind = .bot(try c.decode(SharedBot.self, forKey: .bot))
        default: throw DecodingError.dataCorruptedError(forKey: .heron, in: c, debugDescription: "neither a job nor a bot")
        }
    }

    var json: IntelligenceJSON {
        switch kind {
        case let .job(job): .object(["heron": .string("job"), "format": .number(Double(format)), "job": job.json])
        case let .bot(bot): .object(["heron": .string("bot"), "format": .number(Double(format)), "bot": bot.json])
        }
    }

    public var name: String {
        switch kind {
        case let .job(job): job.name
        case let .bot(bot): bot.name
        }
    }

    public var isBot: Bool { if case .bot = kind { true } else { false } }

    public var job: SharedJob? {
        get { if case let .job(job) = kind { job } else { nil } }
        set { if let newValue { kind = .job(newValue) } }
    }

    public var bot: SharedBot? {
        get { if case let .bot(bot) = kind { bot } else { nil } }
        set { if let newValue { kind = .bot(newValue) } }
    }
}

/// A job on this computer. The key says where it is from.
public struct SharedRow: Sendable, Equatable, Decodable, Identifiable {
    public struct Bot: Sendable, Equatable, Decodable { public var id: String; public var name: String }

    static let filePrefix = "file:"

    public var key: String
    public var job: SharedJob
    /// The bot it came with, which does it.
    public var bot: Bot?
    public var at: Double?
    public var id: String { key }
    public var isBorrowed: Bool { key.hasPrefix(Self.filePrefix) }
    /// Its id for removing it. Nil for a job that did not come from a file.
    public var fileID: String? { isBorrowed ? String(key.dropFirst(Self.filePrefix.count)) : nil }
}

public struct SharedJobs: Sendable, Equatable, Decodable {
    public var ready: [SharedRow]
    /// From files someone else made.
    public var files: [SharedRow]
    /// Tasks the owner showed Heron.
    public var shown: [SharedRow]
}

/// What would go in a file, and what was taken out of it.
public struct SharedDraft: Sendable, Equatable, Decodable {
    public struct Removed: Sendable, Equatable, Decodable { public var what: String; public var count: Int }

    public var file: SharedThing
    public var removed: [Removed]
    /// Names and quoted words only the owner can judge. A packed file doesn't list them.
    public var lookAt: [String]?

    public init(file: SharedThing, removed: [Removed], lookAt: [String]?) { (self.file, self.removed, self.lookAt) = (file, removed, lookAt) }
}

/// A file ready to be saved.
public struct SharedFile: Sendable, Equatable, Decodable {
    public var name: String
    public var text: String
    public var file: SharedThing
    public var removed: [SharedDraft.Removed]
    /// Something more was taken out, so the owner has to see it again before it is saved.
    public var changed: Bool
}

/// What is in a file from someone else.
public struct SharedJobComparison: Sendable, Equatable, Decodable, Identifiable {
    public struct StepAt: Sendable, Equatable, Decodable {
        public let number: Int
        public let step: ShownStep
        public var external: Bool { step.how == .browser || step.how == .connected || step.asks }
    }

    public struct InputChange: Sendable, Equatable, Decodable {
        public let name: String
        public let before: Bool?
        public let after: Bool?

        public var summary: String {
            let mode = { (changes: Bool) in changes ? "ask each time" : "remember on this Mac" }
            switch (before, after) {
            case let (.some(old), .some(new)): return "\(name) changed from “\(mode(old))” to “\(mode(new))”"
            case let (.none, .some(new)): return "New input “\(name)” will \(mode(new))"
            case (.some, .none): return "Removed input “\(name)”"
            case (.none, .none): return "Check input “\(name)”"
            }
        }
    }

    public var id: String { key }
    public let key: String
    public let name: String
    public let at: Double
    public let linkedBot: Bool
    public let localInputs: [String]
    public let newDestinations: [String]
    public let insertedSteps: [StepAt]
    public let removedSteps: [StepAt]
    public let changedInputs: [InputChange]
    public let previousRules: String?
    public let previousAbout: String?

    public var samePlan: Bool {
        insertedSteps.isEmpty && removedSteps.isEmpty && changedInputs.isEmpty && previousRules == nil && previousAbout == nil
    }
}

public struct SharedArrival: Sendable, Equatable, Decodable {
    public var file: SharedThing
    public var check: String
    /// Web and email addresses it names.
    public var addresses: [String]
    /// How many hidden characters were taken out.
    public var hidden: Int
    public var comparisons: [SharedJobComparison]?
    public var isRevision: Bool { comparisons?.isEmpty == false }

    public var comparisonNotice: String? {
        guard file.job != nil else { return nil }
        guard let comparisons else { return "No comparison is available. Review every step." }
        switch comparisons.count {
        case 0: return "No saved job matched by name. A renamed job can appear as new."
        case 1: return "One possible match by name. Check that it’s the copy you meant to compare."
        default: return "\(comparisons.count) possible matches by name. Check each copy’s date and code."
        }
    }

    public var stepsToReview: [Int] {
        guard let job = file.job else { return [] }
        return job.steps.enumerated().compactMap { index, step in
            let item = SharedJobComparison.StepAt(number: index + 1, step: step)
            return item.external ? item.number : nil
        }
    }

    public var rememberedInputNames: [String] {
        file.job?.inputs.filter { !$0.changes }.map(\.name) ?? []
    }
}

public enum SharedReading: Sendable, Equatable {
    case arrival(SharedArrival)
    /// An automation, which has its own page.
    case automation(String)
}

private struct SharedRun: Decodable { var sessionId: String }
private struct SharedAutomation: Decodable { var automation: String? }

public extension CoreClientProtocol {
    func sharedJobs(_ request: SharedRequest = .list) async throws -> SharedJobs { try CoreWire.decode(SharedJobs.self, try await shared(request)) }
    /// The conversation the job runs in.
    func startJob(key: String, values: [String: String], policy: JobModelPolicy? = nil) async throws -> String {
        let request = policy.map { SharedRequest.policyRun(key: key, values: values, policy: $0) } ?? .run(key: key, values: values)
        return try CoreWire.decode(SharedRun.self, try await shared(request)).sessionId
    }
    func sharedDraft(_ request: SharedRequest) async throws -> SharedDraft { try CoreWire.decode(SharedDraft.self, try await shared(request)) }
    func packShared(_ thing: SharedThing) async throws -> SharedFile { try CoreWire.decode(SharedFile.self, try await shared(.pack(thing))) }
    func readShared(_ text: String) async throws -> SharedReading {
        let data = try await shared(.read(text: text))
        if let name = try CoreWire.decode(SharedAutomation.self, data).automation { return .automation(name) }
        return .arrival(try CoreWire.decode(SharedArrival.self, data))
    }
}
