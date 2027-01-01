import Foundation

/// Something that goes along with a message: a picture, a document as its words, or the address of a page.
public struct SharedThing: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    /// A picture's bytes. Empty for anything else.
    public var data = Data()
    /// A document's words.
    public var text: String?
    /// A page's address. The owner picked the page, but somebody else wrote the address.
    public var link: URL?

    /// The most things one message can carry, as the computer has it.
    public static let most = 6
    /// The longest document, in characters, as the computer counts them.
    public static let mostText = 100_000
    /// The largest picture, in bytes.
    public static let mostData = 3_750_000

    public init(name: String, data: Data = Data(), text: String? = nil) { (self.name, self.data, self.text) = (name, data, text) }

    init(link: URL) { (name, self.link) = (link.host() ?? "", link) }

    var isPicture: Bool { text == nil && link == nil }
}

/// A message on its way to the computer.
public struct Outgoing: Codable, Equatable, Identifiable, Sendable {
    /// The message's name. Sent again under the same one, the computer does it only once.
    public var id = UUID().uuidString
    public var text: String
    /// Without it a new conversation starts.
    public var session: String?
    public var agent: String?
    public var things: [SharedThing] = []
    /// The text itself may come from outside, so the computer must not take it for the owner's own words.
    public var outside: Bool?

    public init(_ text: String, session: String? = nil, agent: String? = nil, things: [SharedThing] = [], outside: Bool = false) {
        (self.text, self.session, self.agent, self.things, self.outside) = (text, session, agent, things, outside ? true : nil)
    }

    /// What came in from another app. All of it goes along as something from outside, the links too, so that
    /// only the owner's own words are the message.
    public init(note: String, links: [URL], things: [SharedThing]) {
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let ask = !note.isEmpty ? note
            : links.isEmpty ? "What is this, and is there something I should do about it?"
            : links.count == 1 ? "Open this link and tell me what matters in it." : "Open these links and tell me what matters in them."
        self.init(ask, things: links.map(SharedThing.init(link:)) + things)
    }

    /// A web address that can go along. Nil for any other, and for one with a name and password in it.
    public static func link(_ url: URL) -> URL? {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host()?.isEmpty == false, url.user() == nil, url.password() == nil else { return nil }
        let text = url.absoluteString
        return text.count <= 2_000 && text.unicodeScalars.allSatisfy { $0.isASCII && $0.value > 0x20 } ? url : nil
    }
}

/// What the app and its share sheet both reach.
public enum AppGroup {
    /// Named in the Info.plist of each. Empty in tests.
    static let id = Bundle.main.object(forInfoDictionaryKey: "HeronGroup") as? String ?? ""
    /// The Keychain group for the paired computers. Only the app and its share sheet are in it.
    static let computers = Bundle.main.object(forInfoDictionaryKey: "HeronComputers") as? String ?? ""
    public static var settings: UserDefaults { id.isEmpty ? .standard : UserDefaults(suiteName: id) ?? .standard }
    static var folder: URL? { id.isEmpty ? nil : FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) }
}
