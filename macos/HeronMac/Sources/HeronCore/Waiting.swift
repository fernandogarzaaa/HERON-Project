import Foundation

/// A message the owner sent while Heron was still replying, kept until Heron gets to it.
public struct WaitingMessage: Sendable, Equatable, Decodable, Identifiable {
    public enum When: String, Sendable, Decodable {
        /// At the reply's next step. One that comes too late for that is answered next.
        case now
        /// As the next message, once the reply is done.
        case next
    }

    public var id: String
    public var text: String
    public var when: When
    /// The reply it waited for was stopped or failed, or Heron restarted. It is never sent on its own.
    public var held: Bool

    public init(id: String, text: String, when: When, held: Bool = false) {
        self.id = id
        self.text = text
        self.when = when
        self.held = held
    }
}

/// What became of a message sent while Heron was replying.
public enum BusySend: Sendable, Equatable {
    case waiting(WaitingMessage)
    /// Heron had just finished, so the message started a reply of its own.
    case started(ChatStart)
}
