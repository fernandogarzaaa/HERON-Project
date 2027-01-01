import CryptoKit
import Foundation

/// What a computer tells the phone. It travels sealed with a key only this phone and that computer
/// have, so neither Apple nor the relay in between can read it.
public struct PushNote: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case needs, done, notice
        /// An agent calls: the phone rings.
        case call
        /// Nobody took the call. Calling back is a tap away.
        case missed = "missed_call"
        /// The call ended elsewhere.
        case over = "call_over"
    }

    public var kind: Kind
    public var title: String
    public var body: String
    public var session: String?
    /// How it may interrupt: `passive`, `active` or `time-sensitive`.
    public var level: String
    /// This phone's id at the computer that sent it.
    public var computer: String
    /// When it was sealed, in seconds. Nil from a computer too old to say.
    public var at: Double?
    /// The call it is about.
    public var ring: String?
    /// The question it is about. Nil from a computer too old to say.
    public var need: String?
    /// How many agents work and how many questions wait. Nil when the computer didn't count, which is not zero.
    public var working: Int?
    public var waiting: Int?

    /// Open the box with the key of each paired computer. Nil when none of them sealed it.
    public static func open(_ box: String, keys: [String: Data]) -> PushNote? {
        guard let bytes = Data(base64Encoded: box), let sealed = try? AES.GCM.SealedBox(combined: bytes) else { return nil }
        for (computer, key) in keys where key.count == 32 {
            guard let plain = try? AES.GCM.open(sealed, using: SymmetricKey(data: key), authenticating: Data("heron-push-v1".utf8)) else { continue }
            guard let note = try? JSONDecoder().decode(PushNote.self, from: plain), note.computer == computer else { return nil }
            return note
        }
        return nil
    }

    /// Whether it says something about now. An old one, sent again by someone in between, must not pass for news.
    public func isFresh(at now: Date = .now) -> Bool { at.map { abs(now.timeIntervalSince1970 - $0) < 86_400 } ?? true }

    /// A call that reaches the phone this late has stopped ringing at the computer.
    public static let ringSecs = 40.0

    /// What to show of it now: a call that comes too late is a missed one, which makes no sound.
    public func now(_ now: Date = .now) -> PushNote {
        guard kind == .call, let at, now.timeIntervalSince1970 - at > Self.ringSecs else { return self }
        var late = self
        (late.kind, late.title, late.level) = (.missed, "Missed call", "passive")
        return late
    }

    /// The box in a notification from the relay.
    public static func box(in payload: [AnyHashable: Any]) -> String? { (payload["heron"] as? [String: Any])?["box"] as? String }

    /// The note as part of a notification, for the app to find when it is tapped.
    public var payload: [String: String] { ["kind": kind.rawValue, "session": session ?? "", "computer": computer, "ring": ring ?? "", "need": need ?? ""] }
}

/// Where a tapped notification leads.
public struct PushTarget: Equatable, Sendable {
    public var kind: PushNote.Kind
    public var session: String?
    public var computer: String
    public var ring: String?
    public var need: String?

    public init?(_ payload: [AnyHashable: Any]) {
        guard let note = payload["heron-note"] as? [String: String], let kind = note["kind"].flatMap(PushNote.Kind.init), let computer = note["computer"] else { return nil }
        (self.kind, self.computer) = (kind, computer)
        session = note["session"].flatMap { $0.isEmpty ? nil : $0 }
        ring = note["ring"].flatMap { $0.isEmpty ? nil : $0 }
        need = note["need"].flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// How a ringing notification looks and sounds. The app registers it, and the part that opens notifications uses it.
public enum RingingNote {
    public static let category = "heron-call"
    public static let answer = "answer"
    public static let later = "later"
    /// In the app itself (packaging/sounds/ring.py makes it). iOS plays a notification's sound for at most 30 seconds.
    public static let sound = "heron-ring.wav"
}
