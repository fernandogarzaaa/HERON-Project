import Foundation

/// What the Watch sends the iPhone while its owner talks there. Only messages from the Watch wake the iPhone app, so the
/// Watch asks for each thing it is to say, and the iPhone keeps it until then.
public struct TalkAsk: Codable, Equatable, Sendable {
    public enum What: Codable, Equatable, Sendable {
        /// Talk to this agent.
        case begin(agent: String)
        /// A phrase was said: which one, counted from 1, its sound, and how long it is in seconds.
        case said(phrase: Int, sound: Data, seconds: Double, cutIn: Bool)
        /// Whatever came after the thing with this number. The answer waits a moment for it.
        case next(after: Int)
        /// Stop the answer.
        case stop
        case hangUp
    }

    public var talk: UUID
    public var what: What

    public init(_ talk: UUID, _ what: What) { (self.talk, self.what) = (talk, what) }
}

/// One thing the iPhone has for the Watch.
public struct TalkTell: Codable, Equatable, Sendable {
    public enum What: Codable, Equatable, Sendable {
        /// The words of the phrase. Empty when there were none.
        case heard(String)
        /// Something to say out loud. A long sentence comes in parts, and only the first has words.
        case says(String, sound: Data)
        /// That was the whole answer.
        case done
        /// Something waits for a yes, which only the iPhone can give.
        case needsYou
        /// The talk is over, and why.
        case over(String?)
    }

    public var number: Int
    /// The phrase it is about. 0 is the greeting.
    public var phrase: Int
    public var what: What

    public init(number: Int, phrase: Int, what: What) { (self.number, self.phrase, self.what) = (number, phrase, what) }

    var size: Int { if case .says(_, let sound) = what { sound.count } else { 0 } }
}

public enum TalkWire {
    /// Apple takes about 64 KB in one message. The rest is room for the words around the sound.
    public static let mostSound = 56_000

    public static func pack<T: Encodable>(_ value: T) -> Data {
        let coder = PropertyListEncoder()
        coder.outputFormat = .binary
        return (try? coder.encode(value)) ?? Data()
    }

    public static func ask(_ data: Data) -> TalkAsk? { try? PropertyListDecoder().decode(TalkAsk.self, from: data) }
    public static func tells(_ data: Data) -> [TalkTell] { (try? PropertyListDecoder().decode([TalkTell].self, from: data)) ?? [] }

    /// As many of them, from the first on, as fit in one message.
    public static func fitting(_ tells: [TalkTell]) -> [TalkTell] {
        var total = 0
        return Array(tells.prefix { tell in
            defer { total += tell.size }
            return total == 0 || total + tell.size <= mostSound
        })
    }
}

/// Finds where a phrase begins and ends by how loud it is. The Watch can't recognize words itself.
public struct SpeechGate: Sendable {
    public enum Heard: Equatable, Sendable {
        /// Nobody speaks yet.
        case quiet
        /// Nobody spoke for a while: what was recorded can go, and a new recording begins.
        case stale
        case speaking
        /// The phrase is over.
        case over
    }

    /// Quiet for this long ends a phrase.
    static let pause = 1.1
    /// A recording is never longer, so it fits in one message.
    static let longest = 24.0
    static let staleAfter = 8.0
    /// How much louder than the room a voice is, in decibels.
    private static let above: Float = 9

    /// How loud the room is, in decibels below the loudest sound.
    private var room: Float = -55
    private var loud = 0
    private var lastLoud: Double?

    public init() {}

    /// How loud it is at `time`, in seconds since the recording began. Asked about ten times a second.
    public mutating func hear(_ level: Float, at time: Double) -> Heard {
        let isLoud = level > max(room + Self.above, -50)
        if !isLoud || lastLoud == nil {
            // Quieter counts at once, louder slowly: a voice is not the room.
            room += (level - room) * (level < room ? 0.4 : 0.02)
        }
        loud = isLoud ? loud + 1 : 0
        // One click or knock is not a voice.
        if loud >= 2 { lastLoud = time }
        guard let lastLoud else { return time >= Self.staleAfter && !isLoud ? .stale : .quiet }
        return time - lastLoud >= Self.pause || time >= Self.longest ? .over : .speaking
    }

    /// Another recording begins in the same room.
    public mutating func again() { (loud, lastLoud) = (0, nil) }
}
