import Foundation

/// What happened while the owner was away, and the year in numbers (`/api/recap`).
public enum RecapRequest: Sendable, Equatable {
    case recap
    /// The owner has read everything up to this second. nil means now: they are using Heron.
    case seen(until: Int?)
    case year(Int)
    /// How many minutes this agent's usual job took the owner before. 0 takes the answer back.
    case estimate(agent: String, minutes: Int)

    var wire: (method: String, path: String, query: [URLQueryItem], body: [String: Any]?) {
        switch self {
        case .recap: return ("GET", "/recap", [], nil)
        case let .seen(until):
            var body: [String: Any] = [:]
            if let until { body["until"] = until }
            return ("POST", "/recap/seen", [], body)
        case let .year(year): return ("GET", "/recap/year", [URLQueryItem(name: "year", value: String(year))], nil)
        case let .estimate(agent, minutes): return ("POST", "/recap/estimates", [], ["agent": agent, "minutes": minutes])
        }
    }
}

/// `GET /api/recap`. Every number in it is counted from the core's own records.
public struct Recap: Sendable, Equatable, Decodable {
    public struct Agent: Sendable, Equatable, Decodable {
        public var id: String
        public var name: String
        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    /// One line of the activity log.
    public struct Step: Sendable, Equatable, Decodable {
        public var ts: Int
        public var tool: String
        public var args: String
        public var decision: String
        public var ok: Bool
        public init(ts: Int, tool: String, args: String, decision: String, ok: Bool) {
            self.ts = ts
            self.tool = tool
            self.args = args
            self.decision = decision
            self.ok = ok
        }
    }

    /// One conversation's work while the owner was away.
    public struct Item: Sendable, Equatable, Identifiable, Decodable {
        public var sessionID: String
        public var agent: Agent
        public var title: String
        public var started: Int
        public var ended: Int
        /// Without the time it waited for the owner.
        public var workedSeconds: Int
        public var ok: Bool
        /// Steps that were refused, or wait for the owner. A run can end well without them.
        public var notDone: Int
        /// "2 files changed", counted from the activity log.
        public var facts: [String]
        /// The agent's own last message of this work. nil when it said nothing.
        public var said: String?
        /// The conversation has read outside content.
        public var outside: Bool
        public var steps: [Step]
        public var moreSteps: Int
        public var id: String { sessionID }

        private enum CodingKeys: String, CodingKey {
            case sessionID = "session_id", agent, title, started, ended, workedSeconds = "worked_seconds", ok, notDone = "not_done", facts, said, outside, steps, moreSteps = "more_steps"
        }

        public init(sessionID: String, agent: Agent, title: String, started: Int, ended: Int, workedSeconds: Int, ok: Bool = true,
                    facts: [String] = [], said: String? = nil, outside: Bool = false, steps: [Step] = [], moreSteps: Int = 0, notDone: Int = 0) {
            self.sessionID = sessionID
            self.agent = agent
            self.title = title
            self.started = started
            self.ended = ended
            self.workedSeconds = workedSeconds
            self.ok = ok
            self.notDone = notDone
            self.facts = facts
            self.said = said
            self.outside = outside
            self.steps = steps
            self.moreSteps = moreSteps
        }
    }

    public var since: Int
    public var until: Int
    /// Worth opening on its own: the owner was gone for a while and something ended.
    public var show: Bool
    public var items: [Item]
    /// Older work that is not in `items`.
    public var more: Int
    public var finished: Int
    public var failed: Int

    public init(since: Int, until: Int, show: Bool, items: [Item] = [], more: Int = 0, finished: Int = 0, failed: Int = 0) {
        self.since = since
        self.until = until
        self.show = show
        self.items = items
        self.more = more
        self.finished = finished
        self.failed = failed
    }
}

/// `GET /api/recap/year`: counts, times and agents, and nothing about what the work was.
public struct RecapYear: Sendable, Equatable, Decodable {
    public struct Agent: Sendable, Equatable, Identifiable, Decodable {
        public var id: String
        /// nil for an agent that was removed. Its jobs still count.
        public var name: String?
        public var jobs: Int
        public var workedSeconds: Int
        /// Minutes its usual job took the owner before, as the owner said.
        public var estimateMinutes: Int?

        private enum CodingKeys: String, CodingKey { case id, name, jobs, workedSeconds = "worked_seconds", estimateMinutes = "estimate_minutes" }

        public init(id: String, name: String?, jobs: Int, workedSeconds: Int, estimateMinutes: Int? = nil) {
            self.id = id
            self.name = name
            self.jobs = jobs
            self.workedSeconds = workedSeconds
            self.estimateMinutes = estimateMinutes
        }
    }

    public var year: Int
    public var jobs: Int
    /// The first job counted this year. Months before it are unknown, not zero.
    public var since: Int?
    public var months: [Int]
    public var workedSeconds: Int
    public var agents: [Agent]
    /// From the owner's own estimates. nil without one.
    public var savedMinutes: Int?

    private enum CodingKeys: String, CodingKey { case year, jobs, since, months, workedSeconds = "worked_seconds", agents, savedMinutes = "saved_minutes" }

    public init(year: Int, jobs: Int = 0, since: Int? = nil, months: [Int] = Array(repeating: 0, count: 12), workedSeconds: Int = 0,
                agents: [Agent] = [], savedMinutes: Int? = nil) {
        self.year = year
        self.jobs = jobs
        self.since = since
        self.months = months
        self.workedSeconds = workedSeconds
        self.agents = agents
        self.savedMinutes = savedMinutes
    }
}
