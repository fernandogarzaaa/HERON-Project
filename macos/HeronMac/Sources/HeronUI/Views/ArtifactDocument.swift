import SwiftUI
import HeronCore

/// A document's Markdown in parts, as the reader draws it.
enum ArtifactBlock: Equatable {
    case heading(Int, String), paragraph(String), quote(String), code(String), rule
    /// `mark` is "•", "3." or a check box. `depth` counts from 0.
    case item(mark: Mark, depth: Int, String)
    case table(header: [String], rows: [[String]])

    enum Mark: Equatable { case bullet, number(String), check(Bool) }

    static func parse(_ markdown: String) -> [ArtifactBlock] {
        var out: [ArtifactBlock] = []
        var paragraph: [String] = [], quote: [String] = []
        func flush() {
            if !paragraph.isEmpty { out.append(.paragraph(paragraph.joined(separator: " "))); paragraph = [] }
            if !quote.isEmpty { out.append(.quote(quote.joined(separator: " "))); quote = [] }
        }
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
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
                out.append(.item(mark: mark, depth: min(indent / 2, 4), text))
            } else {
                if !quote.isEmpty { flush() }
                paragraph.append(line)
            }
        }
        flush()
        return out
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

/// A document a bot wrote. Its pictures are not loaded, and its links only reach `onLink`.
struct ArtifactDocumentView: View {
    let markdown: String
    let title: String
    let onLink: (ArtifactLink) -> Void
    @Environment(\.heronTheme) private var theme
    @Environment(\.heronTextScale) private var scale

    private var blocks: [ArtifactBlock] {
        let all = ArtifactBlock.parse(markdown)
        // The reader shows the title already.
        if case .heading(1, let first)? = all.first, first.caseInsensitiveCompare(title) == .orderedSame { return Array(all.dropFirst()) }
        return all
    }

    /// Bold, italics, code and links. A link holds its address under Heron's own scheme; anything but a web address is only text.
    static func styled(_ text: String) -> AttributedString {
        guard var out = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else { return AttributedString(text) }
        for run in out.runs where run.link != nil || run.imageURL != nil {
            out[run.range].imageURL = nil
            out[run.range].link = run.link.flatMap { ArtifactLink($0.absoluteString) }.flatMap { ArtifactLink.held($0.url.absoluteString) }
        }
        return out
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: Spacing.s3) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in draw(block) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(theme.ink)
        .textSelection(.enabled)
        .environment(\.openURL, OpenURLAction { url in
            if let link = ArtifactLink.from(held: url) { onLink(link) }
            return .handled
        })
    }

    private var reading: Font { HeronFont.reading(scale: scale) }

    private func words(_ text: String, _ font: Font) -> some View {
        Text(Self.styled(text)).font(font).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func draw(_ block: ArtifactBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            words(text, level == 1 ? HeronFont.title : level == 2 ? HeronFont.title2 : HeronFont.title3)
                .padding(.top, level < 3 ? Spacing.s2 : 0).accessibilityAddTraits(.isHeader)
        case .paragraph(let text): words(text, reading)
        case .quote(let text):
            words(text, reading).foregroundStyle(theme.ink2).padding(.leading, Spacing.s3)
                .overlay(alignment: .leading) { Rectangle().fill(theme.hairline).frame(width: 2) }
        case .code(let text):
            Text(text).font(HeronFont.mono).frame(maxWidth: .infinity, alignment: .leading).padding(Spacing.s3)
                .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(theme.raised))
        case .rule: Rectangle().fill(theme.hairline).frame(height: 1)
        case let .item(mark, depth, text):
            HStack(alignment: .firstTextBaseline, spacing: Spacing.s2) {
                sign(mark)
                words(text, reading)
            }
            .padding(.leading, CGFloat(depth) * Spacing.s5)
        case let .table(header, rows):
            Grid(alignment: .topLeading, horizontalSpacing: Spacing.s4, verticalSpacing: Spacing.s2) {
                GridRow { ForEach(Array(header.enumerated()), id: \.offset) { _, cell in words(cell, reading.weight(.semibold)) } }
                Rectangle().fill(theme.hairline).frame(height: 1)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow { ForEach(Array(row.enumerated()), id: \.offset) { _, cell in words(cell, reading) } }
                }
            }
        }
    }

    @ViewBuilder private func sign(_ mark: ArtifactBlock.Mark) -> some View {
        switch mark {
        case .bullet: Text("•").foregroundStyle(theme.ink3)
        case .number(let n): Text(n).font(reading).monospacedDigit().foregroundStyle(theme.ink3)
        case .check(let done):
            Image(systemName: done ? "checkmark.square.fill" : "square").foregroundStyle(done ? theme.accent : theme.ink3)
                .accessibilityLabel(done ? "Done" : "Not done")
        }
    }
}
