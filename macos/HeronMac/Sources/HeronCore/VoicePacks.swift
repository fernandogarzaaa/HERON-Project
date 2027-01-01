import Foundation

/// The voices of one accent, from `GET /api/voices/packs`.
public struct VoicePack: Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    /// How many voices it has, and how many are not on this Mac.
    public var voices: Int
    public var missing: Int
    /// What downloading the missing ones takes.
    public var bytes: Int64
    /// How many were downloaded and can be removed again. Those in the app can't.
    public var removable: Int

    public init(id: String, title: String, voices: Int, missing: Int, bytes: Int64, removable: Int = 0) {
        self.id = id
        self.title = title
        self.voices = voices
        self.missing = missing
        self.bytes = bytes
        self.removable = removable
    }
}

/// What copies a person's voice. It is not part of the app.
public struct CloningEngine: Sendable, Equatable, Identifiable, Decodable {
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
    /// Why this Mac will have a hard time with it.
    public var warning: String?

    public init(id: String, title: String, about: String, languages: String, bytes: Int64, memory: Int64, credit: String, available: Bool, installed: Bool, warning: String? = nil) {
        (self.id, self.title, self.about, self.languages, self.bytes) = (id, title, about, languages, bytes)
        (self.memory, self.credit, self.available, self.installed, self.warning) = (memory, credit, available, installed, warning)
    }
}

/// What to download or remove.
public enum VoiceWant: Sendable, Equatable {
    case all
    case pack(String)
    case voice(String)
    case engine(String)

    var body: [String: Any] {
        switch self {
        case .all: ["pack": "all"]
        case .pack(let id): ["pack": id]
        case .voice(let id): ["voice_id": id]
        case .engine(let id): ["engine": id]
        }
    }
}

/// The download that runs, or how the last one ended.
public struct VoiceDownload: Sendable, Equatable {
    public enum State: String, Sendable { case running, done, failed, cancelled }

    public var want: VoiceWant
    public var state: State
    public var received: Int64
    public var bytes: Int64
    public var error: String?

    public init(want: VoiceWant, state: State, received: Int64 = 0, bytes: Int64 = 0, error: String? = nil) {
        self.want = want
        self.state = state
        self.received = received
        self.bytes = bytes
        self.error = error
    }

    /// From 0 to 1.
    public var fraction: Double { bytes > 0 ? min(1, Double(received) / Double(bytes)) : 0 }
}

public struct VoicePackListing: Sendable, Equatable {
    /// False when this Heron can't speak with these voices, as on an Intel Mac.
    public var available: Bool
    public var packs: [VoicePack]
    public var engines: [CloningEngine]
    public var missing: Int
    public var bytes: Int64
    public var download: VoiceDownload?

    public init(available: Bool, packs: [VoicePack], engines: [CloningEngine] = [], missing: Int, bytes: Int64, download: VoiceDownload? = nil) {
        self.available = available
        self.packs = packs
        self.engines = engines
        self.missing = missing
        self.bytes = bytes
        self.download = download
    }

    public var isDownloading: Bool { download?.state == .running }
}

extension CoreWire {
    /// `GET /api/voices/packs`, and the answer when a download starts.
    public static func voicePacks(_ data: Data) throws -> VoicePackListing {
        struct Pack: Decodable { var id: String; var title: String; var voices: Int; var missing: Int; var bytes: Int64; var removable: Int? }
        struct Job: Decodable { var pack: String?; var voice_id: String?; var engine: String?; var received: Int64; var bytes: Int64; var state: String; var error: String? }
        struct DTO: Decodable { var available: Bool; var packs: [Pack]; var engines: [CloningEngine]?; var missing: Int; var bytes: Int64; var job: Job? }
        let d = try JSONDecoder().decode(DTO.self, from: data)
        let download = d.job.flatMap { job -> VoiceDownload? in
            guard let state = VoiceDownload.State(rawValue: job.state) else { return nil }
            let want: VoiceWant = job.engine.map(VoiceWant.engine) ?? job.voice_id.map(VoiceWant.voice) ?? (job.pack == "all" ? .all : .pack(job.pack ?? ""))
            return VoiceDownload(want: want, state: state, received: job.received, bytes: job.bytes, error: job.error)
        }
        return VoicePackListing(available: d.available,
                                packs: d.packs.map { VoicePack(id: $0.id, title: $0.title, voices: $0.voices, missing: $0.missing, bytes: $0.bytes, removable: $0.removable ?? 0) },
                                engines: d.engines ?? [],
                                missing: d.missing, bytes: d.bytes, download: download)
    }
}
