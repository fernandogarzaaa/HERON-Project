import Foundation
#if !HERON_SHARE_EXTENSION
import HeronAvatar
import HeronInspector
#endif

// What the computer sends. Every type reads only what the phone shows and forgives anything new.

public struct Hello: Decodable, Equatable, Sendable {
    public var computer: String
    public var hosts: [String]
    /// False until the owner has read Heron's risk notice on the computer.
    public var ready: Bool
    /// Where notifications go through. Nil when the computer sends none.
    public var pushRelay: URL?
    /// Whether this phone's signed yes counts at the computer.
    public var approving: Approving?
    /// For the six digits, while the computer waits for them.
    public var approveSalt: Data?
    /// The key of this phone that counts there, or that waits for its digits.
    public var approveKey: Data?
    /// The companies whose AI reads what is written here. Nil from a computer too old to say.
    public var ai: [String]?
    /// The way in when none of the addresses answers.
    public var relay: Relay?
    /// Whether the computer can mark a job whose words may come from outside.
    public var marksOutside: Bool?
    /// True while unrestricted mode is on at the computer. Nil from a computer too old to say.
    public var unrestricted: Bool? = nil
    /// When unrestricted mode ends, if the computer ever times it. Nil while it stays on until someone turns it off.
    public var unrestrictedUntil: Double? = nil
    /// The event cursor just before the computer read its status.
    public var eventsSince: Int? = nil
    /// Older computers send only the boolean.
    public var unrestrictedMode: UnrestrictedModeStatus? = nil

    public init(computer: String, hosts: [String], ready: Bool, pushRelay: URL? = nil, approving: Approving? = nil,
                approveSalt: Data? = nil, approveKey: Data? = nil, ai: [String]? = nil, relay: Relay? = nil,
                marksOutside: Bool? = nil, unrestricted: Bool? = nil, unrestrictedUntil: Double? = nil,
                unrestrictedMode: UnrestrictedModeStatus? = nil, eventsSince: Int? = nil) {
        self.eventsSince = eventsSince
        (self.computer, self.hosts, self.ready, self.pushRelay, self.approving) = (computer, hosts, ready, pushRelay, approving)
        (self.approveSalt, self.approveKey, self.ai, self.relay, self.marksOutside) = (approveSalt, approveKey, ai, relay, marksOutside)
        (self.unrestricted, self.unrestrictedUntil, self.unrestrictedMode) = (unrestricted, unrestrictedUntil, unrestrictedMode)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        eventsSince = try c.decodeIfPresent(Int.self, forKey: .eventsSince)
        computer = try c.decode(String.self, forKey: .computer)
        hosts = try c.decode([String].self, forKey: .hosts)
        ready = try c.decode(Bool.self, forKey: .ready)
        pushRelay = try c.decodeIfPresent(URL.self, forKey: .pushRelay)
        approving = try c.decodeIfPresent(Approving.self, forKey: .approving)
        approveSalt = try c.decodeIfPresent(Data.self, forKey: .approveSalt)
        approveKey = try c.decodeIfPresent(Data.self, forKey: .approveKey)
        ai = try c.decodeIfPresent([String].self, forKey: .ai)
        relay = try c.decodeIfPresent(Relay.self, forKey: .relay)
        marksOutside = try c.decodeIfPresent(Bool.self, forKey: .marksOutside)
        unrestrictedMode = try c.decodeIfPresent(UnrestrictedModeStatus.self, forKey: .unrestrictedMode)
        let legacy = try c.decodeIfPresent(Bool.self, forKey: .unrestricted)
        unrestricted = unrestrictedMode.map { $0.active && $0.expired != true } ?? legacy
        if unrestricted != true {
            unrestrictedUntil = nil
        } else if let expires = unrestrictedMode?.expiresAt, expires > 0 {
            unrestrictedUntil = expires
        } else if let remaining = unrestrictedMode?.remainingSecs, remaining > 0 {
            unrestrictedUntil = Date().timeIntervalSince1970 + Double(remaining)
        } else {
            unrestrictedUntil = try c.decodeIfPresent(Double.self, forKey: .unrestrictedUntil)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case computer, hosts, ready, pushRelay, approving, approveSalt, approveKey, ai, relay, marksOutside
        case unrestricted, unrestrictedUntil, unrestrictedMode, eventsSince
    }
}

public struct UnrestrictedModeStatus: Decodable, Equatable, Sendable {
    public var active: Bool
    public var expiresAt: Double?
    public var remainingSecs: Int?
    public var expired: Bool?
}

/// How far the owner is with letting this phone allow things. `waiting` is for six digits to be typed at the computer.
public enum Approving: String, Decodable, Sendable {
    case off, waiting, on
    public init(from decoder: Decoder) throws { self = Approving(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .off }
}

/// A server that carries the phone's sealed connection to the computer. It can't read it.
public struct Relay: Codable, Equatable, Sendable {
    /// `https://host`, or the host alone, as a pairing code has it.
    public var url: String
    public var room: String
    public var key: String

    public init(url: String, room: String, key: String) { (self.url, self.room, self.key) = (url, room, key) }

    /// Nil when the address is more than a host.
    var host: String? {
        let name = url.hasPrefix("https://") ? String(url.dropFirst(8)) : url
        return PairLink.isHost(name) ? name : nil
    }

    var isUsable: Bool { host != nil && !room.isEmpty && !key.isEmpty && room.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") } }
}

/// How many jobs were really finished, and the last of them. The computer counts.
#if !HERON_SHARE_EXTENSION
public struct Finished: Decodable, Equatable, Sendable {
    public struct Job: Decodable, Equatable, Sendable, Hashable {
        /// Nil when its conversation was deleted.
        public var sessionId: String?
        public var title: String
        public var agent: String
        public var at: Double

        public init(sessionId: String?, title: String, agent: String, at: Double) { (self.sessionId, self.title, self.agent, self.at) = (sessionId, title, agent, at) }
    }
    public var total = 0
    public var byAgent: [String: Int] = [:]
    public var latest: [Job] = []

    public init(total: Int = 0, byAgent: [String: Int] = [:], latest: [Job] = []) { (self.total, self.byAgent, self.latest) = (total, byAgent, latest) }

    enum CodingKeys: String, CodingKey { case total, byAgent, latest }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        total = try c.decode(Int.self, forKey: .total)
        byAgent = try c.decode([String: Int].self, forKey: .byAgent)
        latest = try c.decode([Job].self, forKey: .latest)
    }
}

/// One agent and how it looks.
struct Dressed: Decodable { var id: String; var look: AgentLook }
struct Wardrobe: Decodable { var looks: [Dressed] }

/// A look made from the owner's words, to try on.
public struct Fitting: Decodable, Equatable, Sendable {
    public var look: AgentLook
    /// What the model could not do, in its words.
    public var note: String?

    public init(look: AgentLook, note: String? = nil) { (self.look, self.note) = (look, note) }
}

extension AgentLook {
    /// As the computer reads it.
    var fields: [String: String] {
        ["body": body, "color": color, "outfit": outfit, "skin": skin, "hair": hair, "hat": hat, "glasses": glasses, "face": face, "wear": wear, "mark": mark, "build": build, "desk": desk]
    }
}

/// Something said on a call.
public struct Said: Equatable, Sendable {
    public var text: String
    public var agent: String
    public var session: String?
    /// When it was said, in milliseconds.
    public var start: Int64
    public var end: Int64
    /// It cut off the last answer.
    public var interrupted: Bool
    /// The owner is driving, and sees nothing of the conversation.
    public var inCar = false
    /// Shows the computer that the owner looked at this phone when the call began.
    public var pass: String?
}

public struct Today: Decodable, Equatable, Sendable {
    public struct Event: Decodable, Equatable, Sendable {
        public var title: String
        public var start: Double?

        public init(title: String, start: Double? = nil) { (self.title, self.start) = (title, start) }

        /// The computer sends a line, such as "(invite) [Google Calendar] Design review — Thu 14:00".
        public init(from decoder: Decoder) throws {
            var line = Substring(try decoder.singleValueContainer().decode(String.self))
            if line.hasPrefix("(invite) ") { line = line.dropFirst(9) }
            if line.hasPrefix("["), let end = line.range(of: "Calendar] ") { line = line[end.upperBound...] }
            if let dash = line.range(of: " — ", options: .backwards) { line = line[..<dash.lowerBound] }
            self.init(title: String(line))
        }
    }
    public struct Due: Decodable, Equatable, Sendable {
        public var id: Int
        public var title: String
        public var overdue: Bool
        /// Its words may come from outside. Nil from a computer too old to say.
        public var outside: Bool?
        /// Only what is surely the owner's own is sent with one tap.
        var isOwn: Bool { outside == false }
        public var ask: String { "Help me get this done: \(title)" }
    }
    public var events: [Event]
    public var lakeWeather: String?
    public var calendarChanges: [String]?
    public var mailProgress: [String]?
    public var dueTasks: [Due]
    public var newMail: Int
    public var paused: Bool

    public init(events: [Event] = [], dueTasks: [Due] = [], newMail: Int = 0, paused: Bool = false) {
        (self.events, self.dueTasks, self.newMail, self.paused) = (events, dueTasks, newMail, paused)
    }
}

/// One of the owner's agents, and what it is doing now.
public struct Worker: Decodable, Equatable, Identifiable, Sendable {
    public enum State: String, Decodable, Sendable {
        case waiting, working, talking, thinking, listening, error, done, idle
        public init(from decoder: Decoder) throws { self = State(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .idle }
    }
    public var id: String
    public var name: String
    public var state: State
    /// False for a bot that is only a guest in a team chat, so it can't be written to by itself.
    public var saved: Bool
    public var look: AgentLook?
    public var sessionId: String?
    public var tool: String?
    public var detail: String?

    public var isBusy: Bool { state != .idle && state != .done }
}

struct Office: Decodable { var agents: [Worker] }

public struct Conversation: Decodable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var updatedAt: Double
}

public struct Transcript: Decodable, Equatable, Sendable {
    public struct Message: Decodable, Equatable, Sendable {
        public struct Call: Decodable, Equatable, Sendable {
            public struct Function: Decodable, Equatable, Sendable { public var name: String }
            public var id: String?
            public var function: Function

            public init(id: String?, name: String) { (self.id, function) = (id, Function(name: name)) }
        }
        public var role: String
        public var content: String?
        public var toolCalls: [Call]?
        public var sources: [FileCitation]?
        /// The call that this message is the result of.
        public var toolCallId: String?

        public init(role: String, content: String?, toolCalls: [Call]? = nil, toolCallId: String? = nil) { (self.role, self.content, self.toolCalls, self.toolCallId) = (role, content, toolCalls, toolCallId) }
    }
    public var id: String
    public var title: String
    public var messages: [Message]
    public var busy: Bool
    public var team: Bool

    /// The conversation as the phone shows it: what was said, with the steps in between counted, and the cards that were shown
    /// on calls. A card counts only as the result of the call that shows one: what other tools bring home is never drawn as one.
    public var lines: [ChatLine] {
        var out: [ChatLine] = []
        var steps = 0
        var shows: Set<String> = []
        for (i, m) in messages.enumerated() {
            let calls = m.toolCalls ?? []
            steps += calls.filter { $0.function.name != CallCard.tool }.count
            shows.formUnion(calls.filter { $0.function.name == CallCard.tool }.compactMap(\.id))
            if m.role == "tool", let id = m.toolCallId, shows.contains(id), let card = m.content.flatMap(CallCard.init(result:)) {
                out.append(ChatLine(id: "\(i)", mine: false, text: card.title, card: card))
            }
            guard m.role == "user" || m.role == "assistant", let text = m.content?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { continue }
            let mine = m.role == "user"
            out.append(ChatLine(id: "\(i)", mine: mine, text: text, steps: mine ? 0 : steps, sources: mine ? [] : (m.sources ?? [])))
            steps = 0
        }
        return out
    }
}

public struct ChatLine: Equatable, Identifiable, Sendable {
    public var id: String
    public var mine: Bool
    public var text: String
    /// How many things Heron did before saying this.
    public var steps = 0
    /// Something the agent showed on a call. `text` is then its title.
    public var card: CallCard?
    public var sources: [FileCitation] = []
}

/// Something Heron may not do without the owner.
public struct Need: Decodable, Equatable, Identifiable, Sendable {
    /// `live`: a reply is stopped at it right now. `parked`: put aside, and done when allowed. `job`: the owner wants to run this job now.
    public enum Kind: Equatable, Sendable { case live(String), parked(Int), job(Int) }
    public var kind: Kind
    public var tool: String
    public var summary: String
    public var detail: String
    /// Heron read something from outside before asking.
    public var tainted: Bool
    public var sessionId: String
    /// A small thing the computer lets a phone allow as it is.
    public var phoneMayAllow: Bool
    /// The computer takes a yes that the owner signed with their face.
    public var phoneMaySign = false
    /// The computer's name for what a parked question says now. A yes sends it back, so it counts for no other.
    public var card = ""
    /// The rule to offer when the owner says no.
    public var askRule: RuleOffer?
    /// In a team's chat, the name of the bot that asks.
    public var bot: String?
    /// The plain sentence Heron's gate made for this call, with the agent's name. Never the agent's own
    /// words about it. Empty when the computer is older and doesn't send it.
    public var sentence = ""

    public var id: String {
        switch kind {
        case .live(let id): "live-\(id)"
        case .parked(let id): "parked-\(id)"
        case .job(let id): "job-\(id)"
        }
    }

    enum CodingKeys: String, CodingKey { case id, tool, summary, detail, tainted, sessionId, phoneMayAllow, phoneMaySign, card, bot, askRule, sentence }

    public init(kind: Kind, tool: String, summary: String, detail: String = "", tainted: Bool = false, sessionId: String = "", phoneMayAllow: Bool, phoneMaySign: Bool = false) {
        (self.kind, self.tool, self.summary, self.detail) = (kind, tool, summary, detail)
        (self.tainted, self.sessionId, self.phoneMayAllow, self.phoneMaySign) = (tainted, sessionId, phoneMayAllow, phoneMaySign)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = if let id = try? c.decode(Int.self, forKey: .id) { .parked(id) } else { .live(try c.decode(String.self, forKey: .id)) }
        tool = try c.decode(String.self, forKey: .tool)
        summary = try c.decode(String.self, forKey: .summary)
        detail = try c.decodeIfPresent(String.self, forKey: .detail) ?? ""
        tainted = try c.decode(Bool.self, forKey: .tainted)
        sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId) ?? ""
        phoneMayAllow = try c.decodeIfPresent(Bool.self, forKey: .phoneMayAllow) ?? false
        phoneMaySign = try c.decodeIfPresent(Bool.self, forKey: .phoneMaySign) ?? false
        card = try c.decodeIfPresent(String.self, forKey: .card) ?? ""
        askRule = try? c.decodeIfPresent(RuleOffer.self, forKey: .askRule)
        bot = try c.decodeIfPresent(String.self, forKey: .bot)
        sentence = (try? c.decodeIfPresent(String.self, forKey: .sentence)).flatMap { $0 } ?? ""
    }

    /// The sentence a card shows: the signed card's gate sentence, else the list's, else the title made
    /// from the tool alone. Never `summary` or `detail`, which can be the raw command or the agent's words.
    public func cardSentence(signed: String?, who: String) -> String {
        if let signed, !signed.isEmpty { return signed }
        if !sentence.isEmpty { return sentence }
        return title(who: who)
    }

    /// What is asked, in plain words. `who` is the agent that asks.
    public func title(who: String) -> String {
        switch tool {
        case "shell": "\(who) wants to run a command"
        case "run_job": "Run this job now?"
        case "phone_add": "\(who) wants to add something on this iPhone"
        case "write_file", "edit_file": "\(who) wants to change a file"
        case "schedule_add", "save_automation": "\(who) wants to do this later by itself"
        case "web_fetch", "web_search", "browser": "\(who) wants to open a web page"
        case let t where t.contains("email") || t.contains("mail"): "\(who) wants to use your email"
        case let t where t.contains("calendar"): "\(who) wants to use your calendar"
        default: "\(who) wants to go ahead with this"
        }
    }
}

/// An agent calls the owner.
public struct Ringing: Decodable, Equatable, Identifiable, Sendable {
    public enum End: String, Sendable { case answered, declined, later }

    public var id: String
    public var agentId: String
    public var name: String
    /// Why it rings, in a few words.
    public var why: String
    /// How long it still rings.
    public var secs: Int
}

/// What the agent says first when its call is taken. Without a text it says its usual hello.
public struct Opening: Decodable, Equatable, Sendable {
    public var agent: String
    public var text: String
}

/// One event from the computer. Only the fields its `type` has are set.
#endif
public struct HeronEvent: Decodable, Equatable, Sendable {
    public struct Agent: Decodable, Equatable, Sendable { public var id: String; public var name: String }
    public var type: String
    /// The name of a tool call.
    public var call: String? { id?.text }
    /// Some events have a number here, which nothing on the phone reads.
    struct Name: Decodable, Equatable, Sendable {
        var text: String?
        init(_ text: String?) { self.text = text }
        init(from decoder: Decoder) throws { text = try? decoder.singleValueContainer().decode(String.self) }
    }
    var id: Name?
    public var seq: Int?
    public var sessionId: String?
    public var text: String?
    public var message: String?
    public var name: String?
    public var summary: String?
    public var title: String?
    public var agent: Agent?
    /// On a call, who took what was said.
    public var agentId: String?
    /// Whose words the computer took it for: `owner` or `outside`.
    public var verdict: String?
    public var ok: Bool?
    /// In a team's chat, the name of the bot whose turn it is or that said `text`.
    public var bot: String?
    public var approving: Approving?
    /// Something to look at on a call.
    public var card: CallCard?
    /// What an agent asks of this phone.
    public var ask: PhoneAsk?

    public init(_ type: String, seq: Int? = nil, session: String? = nil, text: String? = nil, name: String? = nil, summary: String? = nil) {
        (self.type, self.seq, sessionId, self.text, self.name, self.summary) = (type, seq, session, text, name, summary)
    }
}


/// Safe Mac settings mirrored on the phone: Heron's persona, general preferences, and read-only usage.
public struct ComputerSettings: Decodable, Equatable, Sendable {
    public struct Persona: Decodable, Equatable, Sendable {
        public var name: String
        public var text: String
        public var isDefault: Bool
        public var max: Int

        static func validName(_ trimmed: String) -> Bool {
            (1...40).contains(trimmed.unicodeScalars.count) && !trimmed.unicodeScalars.contains {
                $0.properties.generalCategory == .control || $0.properties.isBidiControl || $0 == "\u{200B}"
            }
        }
    }
    public struct General: Decodable, Equatable, Sendable {
        public var conversationsExpireAfterDays: Int
        public var readRepliesAloud: Bool
        public var autoMemory: Bool

        /// Whether `days` deletes conversations that are kept now.
        func deletesMore(after days: Int) -> Bool {
            days > 0 && (conversationsExpireAfterDays == 0 || days < conversationsExpireAfterDays)
        }
    }
    public struct Usage: Decodable, Equatable, Sendable {
        public struct Day: Decodable, Equatable, Sendable, Identifiable {
            public var day: String
            public var tokens: Int
            public var id: String { day }
        }
        public struct ModelUsage: Decodable, Equatable, Sendable, Identifiable {
            public var model: String
            public var tokens: Int
            public var id: String { model }
        }
        public struct Spending: Decodable, Equatable, Sendable {
            public var today: Double
            public var month: Double
            public var dayLimit: Double?
            public var monthLimit: Double?
            public var todayUnpricedCalls: Int?
            public var unpricedCalls: Int?
            #if !HERON_SHARE_EXTENSION
            public var modelChanges: [ModelChange]?
            #endif

            var todayEstimate: String { estimate(today, todayUnpricedCalls) }
            var monthEstimate: String { estimate(month, unpricedCalls) }

            static func currency(_ amount: Double) -> String {
                amount > 0 && amount < 0.01 ? "Less than one US cent" : amount.formatted(.currency(code: "USD"))
            }

            private func estimate(_ amount: Double, _ missing: Int?) -> String {
                let text = Self.currency(amount)
                guard let missing else { return text + " (priced only)" }
                guard missing > 0 else { return text }
                return amount == 0 ? "Cost unknown" : "\(text) (partial)"
            }
        }
        public var todayTokens: Int
        public var monthTokens: Int
        public var dailyLimit: Int
        public var monthlyLimit: Int
        public var level: String
        public var days: [Day]
        public var models: [ModelUsage]
        public var spending: Spending
    }
    public var persona: Persona
    public var general: General
    public var usage: Usage
}

/// Only safe Mac settings may be sent from the phone.
public struct ComputerSettingsPatch: Encodable, Equatable, Sendable {
    public var name: String?
    public var personality: String?
    public var resetPersonality: Bool?
    public var conversationsExpireAfterDays: Int?
    public var readRepliesAloud: Bool?
    public var autoMemory: Bool?

    enum CodingKeys: String, CodingKey {
        case name
        case personality
        case resetPersonality = "reset_personality"
        case conversationsExpireAfterDays = "conversations_expire_after_days"
        case readRepliesAloud = "read_replies_aloud"
        case autoMemory = "auto_memory"
    }

    public init(name: String? = nil, personality: String? = nil, resetPersonality: Bool? = nil, conversationsExpireAfterDays: Int? = nil, readRepliesAloud: Bool? = nil, autoMemory: Bool? = nil) {
        self.name = name
        self.personality = personality
        self.resetPersonality = resetPersonality
        self.conversationsExpireAfterDays = conversationsExpireAfterDays
        self.readRepliesAloud = readRepliesAloud
        self.autoMemory = autoMemory
    }
}

enum Wire {
    static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(type, from: data)
    }
}

/// Splits an event stream into its `data:` lines. It works on bytes, because `AsyncBytes.lines` also
/// splits on line separators that may stand inside a message.
struct EventLines {
    private var line: [UInt8] = []

    /// The event this byte completes, if any. A line that isn't an event the phone can read is skipped.
    mutating func feed(_ byte: UInt8) -> HeronEvent? {
        guard byte == 0x0A else {
            line.append(byte)
            return nil
        }
        defer { line.removeAll(keepingCapacity: true) }
        guard line.starts(with: Array("data:".utf8)) else { return nil }
        return try? Wire.decode(HeronEvent.self, Data(line.dropFirst(5)))
    }
}
