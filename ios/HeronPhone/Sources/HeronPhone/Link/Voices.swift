import Foundation

/// A voice the computer can speak with.
public struct Voice: Decodable, Identifiable, Hashable, Sendable {
    public var engine: String
    public var id: String
    /// As the computer names it, such as "Heart (American, female)" or "Ana (cloned)".
    public var name: String
    /// Copied from a person.
    public var cloned: Bool?
    /// Whether it can speak right now. The list says so; an answer about one voice does not.
    public var installed: Bool?

    public init(engine: String, id: String, name: String, cloned: Bool? = nil, installed: Bool? = nil) {
        (self.engine, self.id, self.name, self.cloned, self.installed) = (engine, id, name, cloned, installed)
    }

    /// The owner's Personal Voice, which this phone keeps and speaks with by itself.
    static let personal = "personal"
    var isPersonal: Bool { engine == Self.personal }
    var isHere: Bool { installed == true }
    /// The computer's own voice never reaches the phone, and only Kokoro's voices are downloaded one by one.
    var isOffered: Bool { engine != "system" && (isHere || engine == "kokoro") }
    var isClone: Bool { cloned == true }
    /// "Heart" and "American, female".
    var title: String { split.0 }
    var more: String { isPersonal ? "Your Personal Voice, on this phone" : isClone ? "Cloned" : split.1 }

    private var split: (String, String) {
        guard name.hasSuffix(")"), let open = name.range(of: " (", options: .backwards) else { return (name, "") }
        return (String(name[..<open.lowerBound]), String(name[open.upperBound...].dropLast()))
    }
}

/// Whether the computer can copy a voice.
public struct Cloning: Decodable, Equatable, Sendable {
    /// This computer can do it at all.
    public var available: Bool
    /// What it needs has been downloaded.
    public var ready: Bool
    /// The desk microphone tells people apart by voice, so copies are off.
    public var agentLink: Bool
}

/// What the computer can download to speak with, and how the one download goes.
public struct VoicePacks: Decodable, Equatable, Sendable {
    /// Voices that speak with one accent.
    public struct Pack: Decodable, Identifiable, Equatable, Sendable {
        public var id: String
        public var title: String
        public var voices: Int
        public var missing: Int
        /// How many can be removed again. Those in Heron itself can't.
        public var removable: Int
        public var bytes: Int64
    }

    /// What copies a person's voice.
    public struct Engine: Decodable, Identifiable, Equatable, Sendable {
        public var id: String
        public var title: String
        public var about: String
        public var languages: String
        public var bytes: Int64
        /// Used while it speaks.
        public var memory: Int64
        public var credit: String
        public var available: Bool
        public var installed: Bool
        /// Why the computer will have a hard time with it.
        public var warning: String?
    }

    public struct Job: Decodable, Equatable, Sendable {
        public var pack: String?
        public var voiceId: String?
        public var engine: String?
        public var received: Int64
        public var bytes: Int64
        public var state: String
        public var error: String?

        var want: Want { engine.map(Want.engine) ?? voiceId.map(Want.voice) ?? .pack(pack ?? "") }
        var isRunning: Bool { state == "running" }
        var part: Double { bytes > 0 ? min(1, Double(received) / Double(bytes)) : 0 }
    }

    /// What to download or remove.
    public enum Want: Equatable, Hashable, Sendable {
        case pack(String), voice(String), engine(String)

        var body: [String: String] {
            switch self {
            case .pack(let id): ["pack": id]
            case .voice(let id): ["voice_id": id]
            case .engine(let id): ["engine": id]
            }
        }
    }

    public var available: Bool
    public var packs: [Pack]
    public var engines: [Engine]
    public var job: Job?

    /// Whether copies speak with the engine that comes closer to the person.
    var closer: Bool { engines.contains { $0.id == "qwen" && $0.installed } }
}

/// The texts one person reads aloud. The first is their yes.
public struct Reading: Decodable, Equatable, Sendable {
    public var id: String
    public var pages: [String]
    var session: UUID?

    private enum CodingKeys: String, CodingKey { case id, pages }
}

struct VoiceList: Decodable { var voices: [Voice] }
struct ChosenVoices: Decodable { var voices: [String: Voice] }
struct MadeClone: Decodable { var clone: Voice? }

extension ComputerLink {
    private struct Choice: Encodable { var engine: String; var id: String }
    private struct Start: Encodable { var name: String; var mine: Bool }
    private struct Take: Encodable { var id: String; var page: Int; var sound: String }

    public func voices() async throws -> [Voice] { try await get(VoiceList.self, "/voices").voices }
    /// The dictionary's keys are agents, which decoding would otherwise change.
    public func chosenVoices() async throws -> [String: Voice] { try JSONDecoder().decode(ChosenVoices.self, from: try await call("/voices/chosen")).voices }

    public func choose(_ voice: Voice, agent: String) async throws -> Voice {
        try Wire.decode(Voice.self, try await call("/voices/chosen/\(agent)", body: JSONEncoder().encode(Choice(engine: voice.engine, id: voice.id))))
    }

    public func sample(_ voice: Voice) async throws -> Data? {
        try await sound([.init(name: "text", value: DemoVoices.sample), .init(name: "engine", value: voice.engine), .init(name: "voice_id", value: voice.id)])
    }

    public func cloning() async throws -> Cloning { try await get(Cloning.self, "/voices/clones") }
    public func voicePacks() async throws -> VoicePacks { try await get(VoicePacks.self, "/voices/packs") }
    public func download(_ want: VoicePacks.Want) async throws -> VoicePacks { try Wire.decode(VoicePacks.self, try await call("/voices/packs", body: JSONEncoder().encode(want.body))) }
    public func cancelDownload() async throws { try await delete("/voices/packs") }
    public func remove(_ want: VoicePacks.Want) async throws -> VoicePacks { try Wire.decode(VoicePacks.self, try await call("/voices/packs/remove", body: JSONEncoder().encode(want.body))) }
    public func startClone(_ name: String, mine: Bool) async throws -> Reading {
        try Wire.decode(Reading.self, try await call("/voices/clones/start", body: JSONEncoder().encode(Start(name: name, mine: mine))))
    }

    public func read(_ reading: Reading, page: Int, sound: Data) async throws -> Voice? {
        let body = try JSONEncoder().encode(Take(id: reading.id, page: page, sound: sound.base64EncodedString()))
        return try Wire.decode(MadeClone.self, try await call("/voices/clones/take", body: body)).clone
    }

    public func stopClone() async throws { try await delete("/voices/clones/start") }
    public func deleteClone(_ id: String) async throws { try await delete("/voices/clones/\(id)") }
}

public extension HeronLink {
    func voices() async throws -> [Voice] { throw LinkError.unreachable }
    func chosenVoices() async throws -> [String: Voice] { throw LinkError.unreachable }
    func choose(_ voice: Voice, agent: String) async throws -> Voice { throw LinkError.unreachable }
    func sample(_ voice: Voice) async throws -> Data? { throw LinkError.unreachable }
    func cloning() async throws -> Cloning { throw LinkError.unreachable }
    func voicePacks() async throws -> VoicePacks { throw LinkError.unreachable }
    func download(_ want: VoicePacks.Want) async throws -> VoicePacks { throw LinkError.unreachable }
    func cancelDownload() async throws { throw LinkError.unreachable }
    func remove(_ want: VoicePacks.Want) async throws -> VoicePacks { throw LinkError.unreachable }
    func startClone(_ name: String, mine: Bool) async throws -> Reading { throw LinkError.unreachable }
    func read(_ reading: Reading, page: Int, sound: Data) async throws -> Voice? { throw LinkError.unreachable }
    func stopClone() async throws {}
    func deleteClone(_ id: String) async throws { throw LinkError.unreachable }
}
