import Foundation

/// One line for a list row, out of text that was written to be read in full.
enum PlainLine {
    /// Markdown without its marks: headings, bullets, quotes, bold, links and code become plain words.
    static func markdown(_ text: String) -> String {
        // A row shows one line, so only the start of a long result is looked at.
        let lines = text.prefix(600).split(whereSeparator: \.isNewline).compactMap { raw -> String? in
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || (line.count >= 3 && line.allSatisfy { "-*_=".contains($0) }) { return nil }
            while line.hasPrefix("> ") { line = String(line.dropFirst(2)) }
            let hashes = line.prefix { $0 == "#" }.count
            if (1...6).contains(hashes), line.dropFirst(hashes).first == " " { line = String(line.dropFirst(hashes + 1)) }
            for mark in ["- [ ] ", "- [x] ", "- ", "* ", "• "] where line.hasPrefix(mark) { line = String(line.dropFirst(mark.count)); break }
            let plain = (try? AttributedString(markdown: line, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))).map { String($0.characters) } ?? line
            return plain.isEmpty ? nil : plain
        }
        return lines.joined(separator: " ")
    }

    /// A command as a list row names it. Many begin by going to the same folder, and then every row looked the same:
    /// what runs comes first and the folder after it. The review shows the command exactly as it runs.
    static func command(_ text: String) -> String {
        guard let match = text.wholeMatch(of: #/cd\s+("[^"$`]+"|'[^']+'|(?:\\.|[^\s\\&;|<>"'$`()])+)\s*&&\s*(\S.*)/#.dotMatchesNewlines()) else { return text }
        let path = String(match.1).trimmingCharacters(in: CharacterSet(charactersIn: "\"'")).replacingOccurrences(of: "\\", with: "")
        guard let folder = path.split(separator: "/").last else { return text }
        return "\(match.2) (in \(folder))"
    }
}
