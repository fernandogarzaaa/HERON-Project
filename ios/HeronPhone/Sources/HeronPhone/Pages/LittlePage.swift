import Foundation

// The documents, trackers and pages Heron's bots make and the owner keeps ("artifacts" at the computer).
// What they say was written by a model: show it, never act on it.

public struct LittlePage: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Sendable { case document, tracker, page, other }
    /// How many things on it can be ticked off, and how many are.
    public struct Ticks: Codable, Equatable, Sendable {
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
public struct PageReading: Codable, Equatable, Sendable {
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

    /// Finds a row again after Heron changed the table meanwhile. Rows that say the same are told apart by what was picked and ticked on them.
    public struct Key: Codable, Equatable, Sendable {
        /// What names the row.
        var words: [String: String]
        var picks: [String: String]
        var checks: [String: String]
        /// How many rows had these words, and how many of them the same picks too.
        var of: Int
        var alike: Int
        /// Which one it was of the rows that were the same in every cell.
        var nth: Int
    }

    enum Place: Equatable { case row(Int), gone, unclear }

    private func cells(_ row: [String], _ kind: (Column) -> Bool) -> [String: String] {
        Dictionary(zip(columns, row).filter { kind($0.0) }.map { ($0.0.name, $0.1) }) { first, _ in first }
    }
    private func words(_ row: [String]) -> [String: String] { cells(row) { !$0.isState } }
    private func picks(_ row: [String]) -> [String: String] { cells(row) { $0.type == "choice" } }
    private func checks(_ row: [String]) -> [String: String] { cells(row) { $0.type == "check" } }

    public func key(_ row: Int) -> Key {
        let mine = rows[row], same = rows.indices.filter { words(rows[$0]) == words(mine) }, alike = same.filter { picks(rows[$0]) == picks(mine) }
        return Key(words: words(mine), picks: picks(mine), checks: checks(mine), of: same.count, alike: alike.count, nth: alike.filter { $0 < row && checks(rows[$0]) == checks(mine) }.count)
    }

    /// Where the row is now. It is unclear when more than one could be meant.
    func place(_ key: Key) -> Place {
        /// Whether a row still says it. A column that Heron added or took away says nothing about which row it is.
        func says(_ now: [String: String], _ then: [String: String]) -> Bool { then.allSatisfy { name, cell in now[name].map { $0 == cell } ?? true } }
        guard rows.isEmpty || columns.contains(where: { key.words[$0.name] != nil }) else { return .unclear }
        let same = rows.indices.filter { says(words(rows[$0]), key.words) }
        guard let only = same.first else { return .gone }
        if key.of == 1, same.count == 1 { return .row(only) }
        let picked = same.filter { says(picks(rows[$0]), key.picks) }, whole = picked.filter { says(checks(rows[$0]), key.checks) }
        if !whole.isEmpty { return .row(whole[min(key.nth, whole.count - 1)]) }
        if key.alike == 1, picked.count == 1 { return .row(picked[0]) }
        // Rows that are the same in every cell stand for one another.
        let left = picked.isEmpty ? same : picked
        guard left.count > 1 || !picked.isEmpty, picked.isEmpty ? left.count == key.of : true, left.allSatisfy({ rows[$0] == rows[left[0]] }) else { return .unclear }
        return .row(left[min(key.nth, left.count - 1)])
    }

    /// How many rows are this line, whatever is ticked on them.
    func count(_ line: [String: String]) -> Int {
        rows.filter { row in zip(columns, row).allSatisfy { $0.type == "check" || (line[$0.name] ?? "") == $1 } }.count
    }
}

/// One thing the owner did on a page. It is kept as what was meant and not as a new text, so it still fits when Heron changed the page meanwhile.
public enum PageEdit: Codable, Equatable, Sendable {
    /// Cells of one row of a tracker, by the columns' names. They change together, so the row is looked for once.
    case change(PageTable.Key, [String: String])
    case add([String: String])
    /// A line whose answer was lost, when the page doesn't show whether it arrived. Only the owner knows whether to add it again.
    case addAgain([String: String])
    case remove(PageTable.Key)
    /// A box in a document, by its words and which of its equals it is.
    case tick(String, nth: Int, Bool)

    public static func set(_ key: PageTable.Key, column: String, _ value: String) -> PageEdit { .change(key, [column: value]) }

    /// The first edits up to one that only the owner can place, in the content, and how many they are.
    static func fitting(_ edits: [PageEdit], to content: String, _ kind: LittlePage.Kind) -> (content: String, count: Int) {
        guard kind == .tracker else { return (apply(edits, to: content, kind), edits.count) }
        guard var table = PageTable(content) else { return (content, 0) }
        for (i, edit) in edits.enumerated() where !edit.change(&table) { return (table.json, i) }
        return (table.json, edits.count)
    }

    /// The content with the edits in it. One whose place is gone is left out.
    static func apply(_ edits: [PageEdit], to content: String, _ kind: LittlePage.Kind) -> String {
        switch kind {
        case .tracker:
            guard var table = PageTable(content) else { return content }
            for edit in edits { _ = edit.change(&table) }
            return table.json
        case .document: return edits.reduce(content) { text, edit in edit.ticked(text) ?? text }
        case .page, .other: return content
        }
    }

    /// False when nobody but the owner can say where it goes.
    private func change(_ table: inout PageTable) -> Bool {
        switch self {
        case .change(let key, let cells):
            let at = table.columns.indices.filter { i in cells[table.columns[i].name] != nil && table.columns.firstIndex { $0.name == table.columns[i].name } == i }
            guard case .row(let row) = table.place(key), !at.isEmpty else { return false }
            for i in at { table.rows[row][i] = cells[table.columns[i].name] ?? "" }
        case .add(let cells): table.rows.append(table.columns.map { cells[$0.name] ?? ($0.type == "check" ? "false" : "") })
        case .addAgain: return false
        case .remove(let key):
            switch table.place(key) {
            case .row(let row): table.rows.remove(at: row)
            case .gone: break
            case .unclear: return false
            }
        case .tick: break
        }
        return true
    }

    /// What is left to do of `edits` when nobody can say whether they arrived. `before` is the page they were made on, `now` the page after other changes.
    static func left(of edits: [PageEdit], before: String, now: String) -> [PageEdit] {
        guard let old = PageTable(before), let new = PageTable(now) else { return edits }
        var added: [[String: String]] = []
        return edits.compactMap { edit in
            switch edit {
            case .add(let cells):
                added.append(cells)
                return new.count(cells) - old.count(cells) >= added.filter { $0 == cells }.count ? nil : .addAgain(cells)
            case .remove(let key):
                let line = key.words.merging(key.picks) { word, _ in word }
                return new.count(line) < old.count(line) ? nil : edit
            case .change(let key, let cells):
                let line = key.words.merging(key.picks) { word, _ in word }.merging(cells) { _, new in new }
                return new.place(key) == .gone && new.count(line) > old.count(line) ? nil : edit
            case .addAgain, .tick: return edit
            }
        }
    }

    /// The same change on a row the owner pointed at.
    func moved(to key: PageTable.Key) -> PageEdit {
        switch self {
        case .change(_, let cells): .change(key, cells)
        case .remove: .remove(key)
        case .add, .addAgain, .tick: self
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
