import Foundation

/// A document's Markdown in parts, as the reader draws it.
enum ArtifactBlock: Equatable {
    case heading(Int, String), paragraph(String), quote(String), code(String), rule
    /// `mark` is "•", "3." or a check box. `depth` counts from 0.
    case item(mark: Mark, depth: Int, String)
    case table(header: [String], rows: [[String]])

    enum Mark: Equatable { case bullet, number(String), check(Bool) }

    static func parse(_ markdown: String) -> [ArtifactBlock] { read(markdown).blocks }

    /// `checks` has the line of each check box, in the order of the blocks.
    private static func read(_ markdown: String) -> (blocks: [ArtifactBlock], checks: [Int]) {
        var out: [ArtifactBlock] = [], checks: [Int] = []
        var paragraph: [String] = [], quote: [String] = []
        func flush() {
            if !paragraph.isEmpty { out.append(.paragraph(paragraph.joined(separator: " "))); paragraph = [] }
            if !quote.isEmpty { out.append(.quote(quote.joined(separator: " "))); quote = [] }
        }
        let lines = lines(markdown)
        var i = 0
        while i < lines.count {
            let raw = lines[i], line = raw.trimmingCharacters(in: .whitespaces)
            i += 1
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                flush()
                let fence = String(line.prefix(3))
                var code: [String] = []
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) { code.append(lines[i]); i += 1 }
                i += 1
                out.append(.code(code.joined(separator: "\n")))
            } else if line.isEmpty {
                flush()
            } else if let level = headingLevel(line) {
                flush()
                out.append(.heading(level, line.dropFirst(level).trimmingCharacters(in: CharacterSet(charactersIn: " #"))))
            } else if isRule(line) {
                flush()
                out.append(.rule)
            } else if line.hasPrefix(">") {
                if !paragraph.isEmpty { flush() }
                quote.append(String(line.drop(while: { $0 == ">" || $0 == " " })))
            } else if line.contains("|"), i < lines.count, isDivider(lines[i]) {
                flush()
                let header = cells(line)
                i += 1
                var rows: [[String]] = []
                while i < lines.count, lines[i].contains("|") {
                    var row = Array(cells(lines[i]).prefix(header.count))
                    row += Array(repeating: "", count: header.count - row.count)
                    rows.append(row)
                    i += 1
                }
                out.append(.table(header: header, rows: rows))
            } else if let (mark, text) = item(line) {
                flush()
                let indent = raw.prefix(while: { $0 == " " || $0 == "\t" }).reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
                if case .check = mark { checks.append(i - 1) }
                out.append(.item(mark: mark, depth: min(indent / 2, 4), text))
            } else {
                if !quote.isEmpty { flush() }
                paragraph.append(line)
            }
        }
        flush()
        return (out, checks)
    }

    private static func lines(_ markdown: String) -> [String] { markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") }

    /// The words behind each check box, in order, without the box.
    static func checks(in markdown: String) -> [String] {
        parse(markdown).compactMap { block -> String? in if case .item(.check(_), _, let text) = block { text } else { nil } }
    }

    /// The same document with one box ticked or cleared, and not a letter else changed. Nil when it has no such box.
    static func ticking(_ markdown: String, box: Int, _ on: Bool) -> String? {
        let checks = read(markdown).checks
        guard checks.indices.contains(box) else { return nil }
        var all = lines(markdown)
        guard let mark = all[checks[box]].range(of: #"\[[ xX]\]"#, options: .regularExpression) else { return nil }
        all[checks[box]].replaceSubrange(mark, with: on ? "[x]" : "[ ]")
        return all.joined(separator: "\n")
    }

    private static func headingLevel(_ line: String) -> Int? {
        let level = line.prefix(while: { $0 == "#" }).count
        return (1...6).contains(level) && line.dropFirst(level).first == " " ? level : nil
    }

    private static func isRule(_ line: String) -> Bool {
        let signs = line.filter { $0 != " " }
        return signs.count >= 3 && Set(signs).count == 1 && "-*_".contains(signs.prefix(1))
    }

    private static func item(_ line: String) -> (Mark, String)? {
        if let bullet = ["- ", "* ", "+ "].first(where: { line.hasPrefix($0) }) {
            let text = String(line.dropFirst(bullet.count))
            if text.hasPrefix("[ ] ") { return (.check(false), String(text.dropFirst(4))) }
            if text.hasPrefix("[x] ") || text.hasPrefix("[X] ") { return (.check(true), String(text.dropFirst(4))) }
            return (.bullet, text)
        }
        let digits = line.prefix(while: { $0.isASCII && $0.isNumber })
        let rest = line.dropFirst(digits.count)
        guard (1...4).contains(digits.count), rest.hasPrefix(". ") || rest.hasPrefix(") ") else { return nil }
        return (.number(String(digits) + "."), String(rest.dropFirst(2)))
    }

    private static func isDivider(_ line: String) -> Bool {
        let parts = cells(line)
        return line.contains("-") && !parts.isEmpty && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0 == "-" || $0 == ":" } }
    }

    private static func cells(_ line: String) -> [String] {
        var text = line.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("|") { text.removeFirst() }
        if text.hasSuffix("|") { text.removeLast() }
        return text.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }
}
