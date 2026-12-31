#if os(macOS) || os(iOS)
import Foundation

private let currencyPrefix: String = {
    let codes = Locale.Currency.isoCurrencies.map(\.identifier).joined(separator: "|")
    return #"(?:[A-Z]{0,2}\p{Sc}|(?:\#(codes))(?:\h*\p{Sc})?)"#
}()

struct ScanCell: Sendable {
    let text: String
    let box: CGRect
    let confidence: Float
    let amountBox: CGRect?

    init(text: String, box: CGRect, confidence: Float, amountBox: CGRect? = nil) {
        self.text = text
        self.box = box
        self.confidence = confidence
        self.amountBox = amountBox
    }

    private static let money = try? NSRegularExpression(
        pattern: #"(?i)(?<!\S)(?:\#(currencyPrefix)\h*)?-?(?:(?:\d{1,3}(?:,\d{3})+|\d+)\.\d{2}|(?:\d{1,3}(?:\.\d{3})+|\d+),\d{2})(?!\S)"#
    )

    static func amounts(in text: String) -> [Range<String.Index>] {
        let range = NSRange(text.startIndex..., in: text)
        return money?.matches(in: text, range: range).compactMap { Range($0.range, in: text) } ?? []
    }
}

struct ScanRow: Identifiable, Sendable {
    let id: Int
    let cells: [ScanCell]
    var text: String { cells.map(\.text).joined(separator: " ") }
    var box: CGRect { cells.reduce(.null) { $0.union($1.box) } }
    var uncertain: Bool { cells.contains { $0.confidence < 0.85 } }
}

struct ScanMatch: Identifiable, Sendable {
    enum Answer: Equatable, Sendable {
        case words
        case amount(String)
        case uncertain
    }

    let row: ScanRow
    let box: CGRect
    let answer: Answer
    var id: Int { row.id }

    func displayRect(in size: CGSize) -> CGRect {
        CGRect(x: box.minX * size.width, y: (1 - box.maxY) * size.height,
               width: box.width * size.width, height: box.height * size.height)
    }
}

struct ScanText: Sendable {
    let rows: [ScanRow]

    init(cells: [ScanCell]) {
        var lines: [[ScanCell]] = []
        for cell in cells.sorted(by: { $0.box.midY > $1.box.midY }) {
            if let previous = lines.last?.first,
               abs(previous.box.midY - cell.box.midY) < min(previous.box.height, cell.box.height) * 0.6 {
                lines[lines.count - 1].append(cell)
            } else {
                lines.append([cell])
            }
        }
        rows = lines.enumerated().map { index, cells in
            ScanRow(id: index + 1, cells: cells.sorted(by: { $0.box.minX < $1.box.minX }))
        }
    }

    private static func words(_ text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
    }

    func find(_ question: String) -> [ScanMatch] {
        let words = Self.words(question)
        let terms = words.subtracting(["a", "an", "the", "my", "is", "are", "what", "s", "where", "when",
                                       "how", "much", "on", "this", "page", "show", "me", "el", "es", "cuál"])
        if terms.isEmpty && !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return [] }
        let asksPrice = !words.isDisjoint(with: ["total", "price", "tax", "subtotal", "balance", "amount", "cost"])
        return rows.compactMap { row in
            let labels = Self.words(row.text)
            guard terms.isSubset(of: labels) else { return nil }
            if terms == ["total"], !labels.isDisjoint(with: ["tax", "discount", "subtotal"]) { return nil }
            guard asksPrice else { return ScanMatch(row: row, box: row.box, answer: row.uncertain ? .uncertain : .words) }
            let amounts = row.cells.flatMap { cell in
                ScanCell.amounts(in: cell.text).map { (String(cell.text[$0]), cell.amountBox ?? cell.box) }
            }
            let text = row.text
            guard amounts.count == 1, let (amount, box) = amounts.first,
                  let span = text.range(of: amount, options: .literal) else {
                return ScanMatch(row: row, box: row.box, answer: .uncertain)
            }
            let before = text[..<span.lowerBound].trimmingCharacters(in: .whitespaces)
            let after = text[span.upperBound...].trimmingCharacters(in: .whitespaces)
            let partial = before.contains(where: \.isNumber) || after.contains(where: \.isNumber)
                || before.range(of: #"(?i)[-−–—+(]\h*\#(currencyPrefix)?$"#, options: .regularExpression) != nil
                || after.first.map { "−-–—+)".contains($0) } == true
            if partial { return ScanMatch(row: row, box: row.box, answer: .uncertain) }
            return ScanMatch(row: row, box: box, answer: row.uncertain ? .uncertain : .amount(amount))
        }
    }

    var suggestions: [NoteDraft] { rows.filter(NoteDraft.isSuggestion).map(NoteDraft.init) }
}

/// The owner's own words for one step. It holds nothing that was only read from the page.
struct KeptStep: Identifiable, Equatable, Sendable {
    let id: Int
    let title: String
    let due: Date?

    /// Nil when the owner wrote nothing of their own.
    init?(_ draft: NoteDraft) {
        let own = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let wrote = !own.isEmpty && own != NoteDraft(draft.source).title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard wrote || draft.due != nil else { return nil }
        (id, title, due) = (draft.id, wrote ? own : "Row \(draft.id)", draft.due)
    }

    var line: String { "• " + title + (due.map { " · " + $0.formatted(date: .long, time: .omitted) } ?? "") }
}

struct NoteDraft: Identifiable, Sendable {
    let source: ScanRow
    var title: String { didSet { included = false } }
    var due: Date? { didSet { included = false } }
    var included = false
    var id: Int { source.id }

    private static let marker = #"(?i)^\s*(?:\[\s*[x✓]?\s*\]|[☐☑☒✓✔✅•*]|[–-](?!\h*(?:\#(currencyPrefix)\h*)?(?:\d|[.,]\d))|\d+[.)](?!\d))\s*"#

    init(_ source: ScanRow) {
        self.source = source
        title = source.text.replacingOccurrences(of: Self.marker, with: "", options: .regularExpression)
    }

    static func isSuggestion(_ row: ScanRow) -> Bool {
        row.text.range(of: marker, options: .regularExpression) != nil ||
            row.text.range(of: #"(?i)^\s*(send|call|check|schedule|review|book|order|follow up|confirm|email|buy|meet|enviar|llamar|revisar|comprar)\b"#, options: .regularExpression) != nil
    }

    static func plan(_ drafts: [Self]) -> String? {
        let lines = drafts.filter(\.included).compactMap { draft -> String? in
            let text = draft.title.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { return nil }
            let date = draft.due.map { " · " + $0.formatted(date: .long, time: .omitted) } ?? ""
            return "• " + text + date
        }
        guard !lines.isEmpty else { return nil }
        return "Reviewed notes\n\n" + lines.joined(separator: "\n") + "\n"
    }
}
#endif
