import CryptoKit
import Foundation

/// What the card on the Lock Screen says about the agents' work. Names and titles are there only when the owner
/// allowed them. What is asked, commands and file names never are.
public struct WorkCard: Codable, Hashable, Sendable {
    public var working: Int
    public var waiting: Int
    /// Nothing runs any more.
    public var over: Bool
    /// Who waits, or works, and in which conversation.
    public var who: String?
    public var title: String?

    public init(working: Int, waiting: Int, who: String? = nil, title: String? = nil) {
        (self.working, self.waiting, self.who, self.title) = (max(0, working), max(0, waiting), who, title)
        over = self.working == 0 && self.waiting == 0
    }

    public var headline: String {
        if waiting > 0 { return who.map { "\($0) needs you" } ?? (waiting == 1 ? "1 needs you" : "\(waiting) need you") }
        if over { return "All done" }
        return who.map { working == 1 ? "\($0) is working" : "\($0) and \(working - 1) more are working" } ?? (working == 1 ? "1 agent is working" : "\(working) agents are working")
    }

    /// Under the headline: the title, or how many work beside the one that waits.
    public var line: String? {
        if over { return nil }
        if let title { return title }
        return waiting > 0 && working > 0 ? "\(working) working" : nil
    }

    private static let seal = Data("heron-card-v1".utf8)
    /// Which computer it is about, and when it was sealed, in seconds.
    private struct Sent: Codable { var computer: String; var at: Double }
    /// The computer says the same again long before this, so an older box says nothing about now.
    static let lasts = 3_600.0
    /// The clocks of the phone and the computer may differ a little.
    static let ahead = 600.0

    /// Open what the computer sent (src/server/phone_card.rs), or the app itself. The key belongs to this one card.
    static func open(_ box: String, key: Data, computer: String, now: Date = .now) -> WorkCard? {
        guard key.count == 32, let bytes = Data(base64Encoded: box), let sealed = try? AES.GCM.SealedBox(combined: bytes),
              let plain = try? AES.GCM.open(sealed, using: SymmetricKey(data: key), authenticating: seal),
              let sent = try? JSONDecoder().decode(Sent.self, from: plain), sent.computer == computer,
              (-ahead...lasts).contains(now.timeIntervalSince1970 - sent.at),
              let card = try? JSONDecoder().decode(WorkCard.self, from: plain), (0...999).contains(card.working), (0...999).contains(card.waiting) else { return nil }
        return card
    }

    /// Seal it as the computer does.
    func sealed(key: Data, computer: String, at now: Date = .now) -> String? {
        struct Whole: Encodable {
            let card: WorkCard, sent: Sent
            func encode(to encoder: Encoder) throws {
                try card.encode(to: encoder)
                try sent.encode(to: encoder)
            }
        }
        guard key.count == 32, let plain = try? JSONEncoder().encode(Whole(card: self, sent: Sent(computer: computer, at: now.timeIntervalSince1970))) else { return nil }
        return try? AES.GCM.seal(plain, using: SymmetricKey(data: key), authenticating: Self.seal).combined?.base64EncodedString()
    }
}

#if os(iOS)
import ActivityKit

/// The card for the agents' work. The app starts it. It changes it too while it is open, and after that the computer does.
public struct WorkActivity: ActivityAttributes, Sendable {
    /// Always sealed, from the app as well as from the computer, whose boxes come through the relay and Apple. So nothing
    /// is shown that wasn't sealed with this card's key.
    public struct ContentState: Codable, Hashable, Sendable {
        public var box: String?
    }

    /// This phone's id at the computer.
    public var computer: String
    /// Opens this card's boxes and nothing else. It stays on the phone; the computer has the other copy.
    public var key: Data
    public var startedAt: Date

    public init(computer: String, startedAt: Date = .now) {
        (self.computer, self.startedAt) = (computer, startedAt)
        key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    /// Nil when the box can't be opened, or is old.
    public func card(_ state: ContentState) -> WorkCard? { state.box.flatMap { WorkCard.open($0, key: key, computer: computer) } }

    public func state(_ card: WorkCard) -> ContentState { ContentState(box: card.sealed(key: key, computer: computer)) }
}

/// The card for a call. Only the app changes it: a call goes on only as long as the app runs.
public struct CallActivity: ActivityAttributes, Sendable {
    public struct ContentState: Codable, Hashable, Sendable {
        /// The agent on the call. Nil when names may not show.
        public var name: String?
        public var isMuted: Bool
        /// Something waits for a yes, which only the app can give.
        public var needsYou: Bool
        public init(name: String?, isMuted: Bool, needsYou: Bool) { (self.name, self.isMuted, self.needsYou) = (name, isMuted, needsYou) }
    }

    public var startedAt: Date
    public init(startedAt: Date) { self.startedAt = startedAt }
}

/// What a button on a card does. iOS runs it in the app, which says here how.
@MainActor
public enum CardButtons {
    public static var hangUp: () -> Void = {}
}
#endif
