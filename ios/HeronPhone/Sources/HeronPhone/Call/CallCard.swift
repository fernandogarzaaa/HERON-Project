import Foundation

/// Something an agent shows while it talks: a place, a page, a file. It is plain text the agent chose, partly from the web or
/// from mail, so it is drawn as text and can do one thing only: open its link, after the owner saw where that leads.
public struct CallCard: Codable, Equatable, Hashable, Sendable {
    /// What the computer itself says about a file.
    public struct File: Codable, Equatable, Hashable, Sendable {
        public var name: String
        public var folder: String
        public var bytes: Int64
        public var modified: Double?
    }

    /// The tool whose result a card is.
    static let tool = "show_card"

    public var title: String
    public var note: String?
    public var facts: [String]?
    public var url: String?
    public var file: File?

    public init(title: String, note: String? = nil, facts: [String]? = nil, url: String? = nil, file: File? = nil) {
        (self.title, self.note, self.facts, self.url, self.file) = (title, note, facts, url, file)
    }

    private struct Result: Codable { var card: CallCard }

    /// From what the tool answered, as the conversation keeps it.
    init?(result: String) {
        guard let made = try? Wire.decode(Result.self, Data(result.utf8)) else { return nil }
        self = made.card
    }

    /// What the tool answers, for the demo.
    var result: String { (try? JSONEncoder().encode(Result(card: self))).map { String(decoding: $0, as: UTF8.self) } ?? "" }

    /// The page the card may open. Nil for anything that isn't one.
    public var link: URL? {
        guard let url = url.flatMap({ URL(string: $0) }), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.user() == nil, let host = url.host(), !host.isEmpty else { return nil }
        return url
    }

    /// Where its link leads, read from the address itself.
    public var site: String? { link?.host().map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } }
}
