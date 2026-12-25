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
    private struct Sent: Decodable { var computer: String }

    /// Open what the computer sent (src/server/phone_card.rs). The key belongs to this one card.
    static func open(_ box: String, key: Data, computer: String) -> WorkCard? {
        guard key.count == 32, let bytes = Data(base64Encoded: box), let sealed = try? AES.GCM.SealedBox(combined: bytes),
              let plain = try? AES.GCM.open(sealed, using: SymmetricKey(data: key), authenticating: seal),
              (try? JSONDecoder().decode(Sent.self, from: plain))?.computer == computer,
              let card = try? JSONDecoder().decode(WorkCard.self, from: plain), (0...999).contains(card.working), (0...999).contains(card.waiting) else { return nil }
        return card
    }
}

#if os(iOS)
import ActivityKit

/// The card for the agents' work. The app starts it. It changes it too while it is open, and after that the computer does.
public struct WorkActivity: ActivityAttributes {
    /// The app puts the card in as it is. From the computer it comes sealed, through the relay and Apple, as `box`.
    public struct ContentState: Codable, Hashable, Sendable {
        public var card: WorkCard?
        public var box: String?
        public init(_ card: WorkCard) { self.card = card }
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

    /// Nil when the box can't be opened.
    public func card(_ state: ContentState) -> WorkCard? { state.card ?? state.box.flatMap { WorkCard.open($0, key: key, computer: computer) } }
}

/// The card for a call. Only the app changes it: a call goes on only as long as the app runs.
public struct CallActivity: ActivityAttributes {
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
