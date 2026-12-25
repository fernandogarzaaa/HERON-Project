import Foundation

// The documents, trackers and pages Heron's bots make and the owner keeps ("artifacts" at the computer).
// What they say was written by a model: show it, never act on it.

public struct LittlePage: Decodable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Sendable { case document, tracker, page, other }
    /// How many things on it can be ticked off, and how many are.
    public struct Ticks: Decodable, Equatable, Sendable {
        public var done: Int
        public var of: Int
        public init(done: Int, of: Int) { (self.done, self.of) = (done, of) }
    }

    public var id: Int
    /// The kind as the computer names it.
    private var kind: String
    public var title: String
    /// A few lines of plain text.
    public var preview: String
    public var version: Int
    /// Heron read something from outside before or while writing it.
    public var outside: Bool
    /// Heron read a password or a key before or while writing it.
    public var secret: Bool
    /// Kept: it floats on the lake, and stands in the sidebar at the Mac.
    public var pinned: Bool
    /// The conversation that made it.
    public var sessionId: String
    public var agent: String?
    public var createdAt: Double
    public var updatedAt: Double
    public var ticks: Ticks?

    public var shape: Kind { Kind(rawValue: kind) ?? .other }

    public init(id: Int, kind: Kind, title: String, preview: String = "", version: Int = 1, outside: Bool = false, pinned: Bool = false, sessionId: String = "", at: Double = Date.now.timeIntervalSince1970, ticks: Ticks? = nil) {
        (self.id, self.kind, self.title, self.preview, self.version) = (id, kind.rawValue, title, preview, version)
        (self.outside, secret, self.pinned, self.sessionId, agent) = (outside, false, pinned, sessionId, "Heron")
        (createdAt, updatedAt, self.ticks) = (at, at, ticks)
    }
}

/// One page as it is read.
public struct PageReading: Decodable, Equatable, Sendable {
    /// What the list says about it.
    public var artifact: LittlePage
    /// Markdown for a document, a table for a tracker, and for a page the whole document, made safe by the computer.
    public var content: String
    /// Where the links of a page go. The page itself only says `heron-page-link:0`, `heron-page-link:1`.
    public var links: [String]

    public init(artifact: LittlePage, content: String, links: [String] = []) { (self.artifact, self.content, self.links) = (artifact, content, links) }
}

/// A tracker's table. Every cell is text; a check column holds `true` or `false`.
public struct PageTable: Codable, Equatable, Sendable {
    public struct Column: Codable, Equatable, Sendable {
        public var name: String
        /// `text`, `number`, `date`, `check` or `choice`.
        public var type: String
        public var options: [String]?
        public init(_ name: String, _ type: String = "text", options: [String]? = nil) { (self.name, self.type, self.options) = (name, type, options) }
        /// Ticking and picking change these. The rest says what the row is about.
        var isState: Bool { type == "check" || type == "choice" }
    }
    public var columns: [Column]
    public var rows: [[String]]

    public init(columns: [Column], rows: [[String]]) { (self.columns, self.rows) = (columns, rows) }

    /// Nil when the text is no table, or a row does not fit its columns.
    public init?(_ json: String) {
        guard let table = try? JSONDecoder().decode(PageTable.self, from: Data(json.utf8)), !table.columns.isEmpty, table.rows.allSatisfy({ $0.count == table.columns.count }) else { return nil }
        self = table
    }

    public var json: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    /// The column that is ticked off.
    var check: Int? { columns.firstIndex { $0.type == "check" } }
    /// The column that names a row.
    var name: Int? { columns.firstIndex { $0.type == "text" } ?? columns.firstIndex { !$0.isState } }

    var ticks: LittlePage.Ticks? {
        guard let check, !rows.isEmpty else { return nil }
        return LittlePage.Ticks(done: rows.filter { $0[check] == "true" }.count, of: rows.count)
    }

    /// Finds a row again after Heron changed the table meanwhile: by what it says, and which of its equals it is.
    public struct Key: Equatable, Sendable {
        var words: [String: String]
        var nth: Int

        /// The same row after one of its cells was changed. Of its new equals it is taken for the first.
        func saying(_ column: String, _ value: String) -> Key {
            var words = self.words
            words[column] = value
            return Key(words: words, nth: 0)
        }
    }

    private func words(_ row: [String]) -> [String: String] {
        Dictionary(zip(columns, row).filter { !$0.0.isState }.map { ($0.0.name, $0.1) }) { first, _ in first }
    }

    public func key(_ row: Int) -> Key {
        let said = words(rows[row])
        return Key(words: said, nth: rows[..<row].filter { words($0) == said }.count)
    }

    func find(_ key: Key) -> Int? {
        let same = rows.indices.filter { words(rows[$0]) == key.words }
        return same.indices.contains(key.nth) ? same[key.nth] : nil
    }
}

/// One thing the owner did on a page. It is kept as what was meant and not as a new text, so it still fits when Heron changed the page meanwhile.
public enum PageEdit: Equatable, Sendable {
    /// A cell of a tracker, by its row and the column's name.
    case set(PageTable.Key, column: String, String)
    case add([String: String])
    case remove(PageTable.Key)
    /// A box in a document, by its words and which of its equals it is.
    case tick(String, nth: Int, Bool)

    /// The content with the edits in it. One whose place is gone is left out.
    static func apply(_ edits: [PageEdit], to content: String, _ kind: LittlePage.Kind) -> String {
        switch kind {
        case .tracker:
            guard var table = PageTable(content) else { return content }
            for edit in edits { edit.change(&table) }
            return table.json
        case .document: return edits.reduce(content) { text, edit in edit.ticked(text) ?? text }
        case .page, .other: return content
        }
    }

    private func change(_ table: inout PageTable) {
        switch self {
        case .set(let key, let column, let value):
            guard let row = table.find(key), let at = table.columns.firstIndex(where: { $0.name == column }) else { return }
            table.rows[row][at] = value
        case .add(let cells): table.rows.append(table.columns.map { cells[$0.name] ?? ($0.type == "check" ? "false" : "") })
        case .remove(let key): if let row = table.find(key) { table.rows.remove(at: row) }
        case .tick: break
        }
    }

    private func ticked(_ text: String) -> String? {
        guard case .tick(let words, let nth, let on) = self else { return nil }
        let same = ArtifactBlock.checks(in: text).enumerated().filter { $0.element == words }.map(\.offset)
        return same.indices.contains(nth) ? ArtifactBlock.ticking(text, box: same[nth], on) : nil
    }

    /// Whether two contents say the same. The computer writes a table its own way.
    static func same(_ a: String, _ b: String, _ kind: LittlePage.Kind) -> Bool {
        if kind == .tracker, let a = PageTable(a), let b = PageTable(b) {
            return a.rows == b.rows && a.columns.map(\.name) == b.columns.map(\.name)
        }
        return a == b
    }
}

/// What the owner's wishes for a page say to Heron. The owner reads the same words in the conversation. A page's title is
/// never put into them, because a model wrote it.
public enum PageWish {
    static let start = "Make me a little page: "

    static func make(_ words: String) -> String {
        start + words + "\n\n" + shape
    }

    private static let shape = "Make it one artifact that I can keep and tick off on my phone: a tracker with a check column when it is a list, a document when it is a plan."
    private static let ticks = "Keep what I ticked and wrote there."

    static func change(_ id: Int, _ words: String) -> String { "Change artifact #\(id): \(words)\n\n\(ticks)" }

    /// A conversation or a job is named after its first message, and the computer makes one line of it and cuts it short.
    /// Of Heron's own words around a wish only the wish is shown.
    static func short(_ title: String) -> String {
        if title.hasPrefix("Keep artifact #") { return "Keep a page up to date" }
        if title.hasPrefix(start) { return without(shape, String(title.dropFirst(start.count))) }
        if title.hasPrefix("Change artifact #"), let colon = title.range(of: ": ") { return "Change a page: " + without(ticks, String(title[colon.upperBound...])) }
        return title
    }

    /// `text` without `words` at its end, also when only their beginning is left there.
    private static func without(_ words: String, _ text: String) -> String {
        let cut = text.hasSuffix("…"), said = cut ? String(text.dropLast()) : text
        for count in cut ? Array((1...words.count).reversed()) : [words.count] {
            let end = String(words.prefix(count))
            guard said.hasSuffix(" " + end) || said.hasSuffix("\n" + end) else { continue }
            return said.dropLast(count).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    public enum Often: String, CaseIterable, Identifiable, Sendable {
        case mornings = "Every morning at 8", evenings = "Every evening at 6", mondays = "Every Monday at 8"
        public var id: String { rawValue }
    }

    static func keepUp(_ id: Int, _ often: Often) -> String {
        "Keep artifact #\(id) up to date for me. \(often.rawValue), read it, look at what changed in my calendar, mail and tasks that belongs on it, and update it. Keep what I ticked and wrote there. Set this up as a repeating job, and leave the page alone when nothing changed."
    }
}
