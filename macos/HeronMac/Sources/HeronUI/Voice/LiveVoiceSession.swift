import Foundation

/// One Talk session. Samples are counted in memory. Nothing is written, and a spoken word cannot approve.
public struct LiveVoiceSession: Equatable, Sendable {
    public private(set) var isOpen = false
    public private(set) var sampleCount = 0
    public private(set) var peak: UInt16 = 0

    public init() {}

    /// The Talk button. Opening starts listening. Closing drops nothing to disk because nothing was stored as audio.
    public mutating func toggle() -> Bool {
        isOpen.toggle()
        return isOpen
    }

    /// Keep a count and a peak. The samples themselves are not retained and are not written.
    public mutating func pushSamples(_ pcm: [Int16]) throws {
        guard isOpen else { throw VoiceSessionError.talkIsOff }
        var loud: UInt16 = 0
        for sample in pcm {
            let value = Int(sample)
            loud = max(loud, UInt16(value < 0 ? -value : value))
        }
        peak = max(peak, loud)
        sampleCount += pcm.count
    }

    /// Audio is not a file. This always refuses, and it does not create one.
    public func persistAudio(_ bytes: [UInt8]) throws {
        _ = bytes
        throw VoiceSessionError.notWritten
    }

    /// A spoken yes is not an approval. The card on screen is the only way to answer.
    public func approvalFromSpeech(_ words: String) throws {
        _ = words
        throw VoiceSessionError.cannotApprove
    }

    /// What to do with a finished utterance. While an approval card is up, a spoken yes or approve changes nothing.
    public static func interpret(_ words: String, approvalWaiting: Bool) -> SpokenTurn {
        let trimmed = words.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = trimmed.lowercased().trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
        if trimmed.isEmpty { return SpokenTurn(words: "", send: false) }
        if approvalWaiting && approvalWords.contains(key) { return SpokenTurn(words: trimmed, send: false) }
        return SpokenTurn(words: trimmed, send: true)
    }

    /// Words that must never be treated as an answer to an approval card.
    public static let approvalWords: Set<String> = ["yes", "approve", "allow", "allow once", "always"]

    /// Shown while Talk is open and no face and voice are enrolled: the core takes what Talk hears as outside
    /// content, so anything that would change or send something asks at the desk.
    public static let outsideContentLine = "Heard as outside content: Heron will ask before changing anything"
}

public struct SpokenTurn: Equatable, Sendable {
    public var words: String
    /// When false, the words are dropped. They are not sent and they do not approve.
    public var send: Bool
}

public enum VoiceSessionError: LocalizedError, Equatable, Sendable {
    case talkIsOff
    case notWritten
    case cannotApprove
    case unavailable
    case noMicrophone
    case lidShut

    public var errorDescription: String? { message }

    public var message: String {
        switch self {
        case .talkIsOff: "Talk is off."
        case .notWritten: "Live voice audio stays on this computer and is not written to disk."
        case .cannotApprove: "A spoken turn cannot approve an action."
        case .unavailable: "Speech recognition on this Mac isn't available."
        case .noMicrophone: "This Mac has no microphone connected."
        case .lidShut: "Your Mac's lid is closed, which turns its microphone off. Open it, or choose another microphone in System Settings › Sound."
        }
    }
}
