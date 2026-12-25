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

    /// The computer's own voice never reaches the phone.
    var isHere: Bool { installed == true && engine != "system" }
    var isClone: Bool { cloned == true }
    /// "Heart" and "American, female".
    var title: String { split.0 }
    var more: String { isClone ? "Cloned" : split.1 }

    private var split: (String, String) {
        guard name.hasSuffix(")"), let open = name.range(of: " (", options: .backwards) else { return (name, "") }
        return (String(name[..<open.lowerBound]), String(name[open.upperBound...].dropLast()))
    }
}

/// Whether the computer can copy a voice, and the copies it holds.
public struct Cloning: Decodable, Equatable, Sendable {
    public struct Download: Decodable, Equatable, Sendable {
        public var running: Bool
        public var received: Int64
        public var bytes: Int64
        public var error: String?
    }

    public struct Copy: Decodable, Identifiable, Equatable, Sendable {
        public var id: String
        public var name: String
        public var title: String
        /// The owner's own voice.
        public var mine: Bool
    }

    /// This computer can do it at all.
    public var available: Bool
    /// What it needs has been downloaded.
    public var ready: Bool
    /// The desk microphone tells people apart by voice, so copies are off.
    public var agentLink: Bool
    public var download: Download
    public var clones: [Copy]
}

/// The texts one person reads aloud. The first is their yes.
public struct Reading: Decodable, Equatable, Sendable {
    public var id: String
    public var pages: [String]
}

struct VoiceList: Decodable { var voices: [Voice] }
struct ChosenVoices: Decodable { var voices: [String: Voice] }
struct MadeClone: Decodable { var clone: Voice? }

extension ComputerLink {
    private struct Choice: Encodable { var engine: String; var id: String }
    private struct Start: Encodable { var name: String; var mine: Bool }
    private struct Take: Encodable { var id: String; var page: Int; var heard: String; var sound: String }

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
    public func downloadCloning() async throws { _ = try await call("/voices/clones/engine", body: Data("{}".utf8)) }
    public func startClone(_ name: String, mine: Bool) async throws -> Reading {
        try Wire.decode(Reading.self, try await call("/voices/clones/start", body: JSONEncoder().encode(Start(name: name, mine: mine))))
    }

    public func read(_ reading: Reading, page: Int, heard: String, sound: Data) async throws -> Voice? {
        let body = try JSONEncoder().encode(Take(id: reading.id, page: page, heard: heard, sound: sound.base64EncodedString()))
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
    func downloadCloning() async throws { throw LinkError.unreachable }
    func startClone(_ name: String, mine: Bool) async throws -> Reading { throw LinkError.unreachable }
    func read(_ reading: Reading, page: Int, heard: String, sound: Data) async throws -> Voice? { throw LinkError.unreachable }
    func stopClone() async throws {}
    func deleteClone(_ id: String) async throws { throw LinkError.unreachable }
}
