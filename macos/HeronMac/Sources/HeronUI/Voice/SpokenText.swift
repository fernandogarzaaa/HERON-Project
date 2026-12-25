import Foundation
import NaturalLanguage

/// Text as it is said: the reply's markdown marks are not read out.
public enum SpokenText {
    /// A reply longer than this is read to the end of the sentence it reaches.
    public static let longest = 3_000

    public static func plain(_ text: String) -> String {
        var result = text
        // Code and tables are for the eye. They are on screen.
        result = result.replacingOccurrences(of: #"(?s)```.*?(```|\z)"#, with: "", options: .regularExpression)
        result = result.replacingOccurrences(of: #"(?m)^\s*\|.*$"#, with: "", options: .regularExpression)
        // Where a sentence came from ("[f3]", "[1]") is for the eye.
        result = result.replacingOccurrences(of: #"[ \t]*\[[fF]?\d{1,6}(\s*[,;]\s*[fF]?\d{1,6})*\](?!\()"#, with: "", options: .regularExpression)
        // [words](address) is read as "words".
        result = result.replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        result = result.replacingOccurrences(of: #"(?m)^\s{0,3}#{1,6}\s+"#, with: "", options: .regularExpression)
        result = result.replacingOccurrences(of: #"(?m)^\s*([-*•]|\d+[.)])\s+"#, with: "", options: .regularExpression)
        // Of a bare address only the site is said.
        result = result.replacingOccurrences(of: #"https?://(?:www\.)?([^\s/)>\]]+)[^\s)>\]]*"#, with: "$1", options: .regularExpression)
        for mark in ["**", "__", "`", "*"] { result = result.replacingOccurrences(of: mark, with: "") }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Text cut into sentences, each short enough for one `/voice/speak` request. The core takes 2,000 characters as Rust
/// counts them, which is Unicode scalars, so pieces are measured in scalars and cut between characters.
public enum SentenceSplitter {
    public static let maxSentenceScalars = 1_500

    /// The sentences of `text`, in order, up to the end of the one that reaches `limit` characters in all.
    public static func split(_ text: String, limit: Int = .max) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = trimmed
        var sentences: [String] = []
        var total = 0
        tokenizer.enumerateTokens(in: trimmed.startIndex..<trimmed.endIndex) { range, _ in
            let sentence = trimmed[range].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !sentence.isEmpty else { return true }
            for piece in clip(sentence) {
                sentences.append(piece)
                total += piece.count
            }
            return total < limit
        }
        return sentences.isEmpty ? clip(trimmed) : sentences
    }

    /// A sentence over the cap is cut between words.
    static func clip(_ sentence: String) -> [String] {
        guard sentence.unicodeScalars.count > maxSentenceScalars else { return [sentence] }
        var pieces: [String] = []
        var current = ""
        var size = 0
        for word in sentence.split(separator: " ", omittingEmptySubsequences: true) {
            var chunks = cut(word)
            let last = chunks.removeLast()
            if !chunks.isEmpty, size > 0 {
                pieces.append(current)
                current = ""
                size = 0
            }
            pieces.append(contentsOf: chunks)
            let lastSize = last.unicodeScalars.count
            if size > 0, size + 1 + lastSize > maxSentenceScalars {
                pieces.append(current)
                current = ""
                size = 0
            }
            current += size == 0 ? last : " " + last
            size += (size == 0 ? 0 : 1) + lastSize
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces
    }

    /// A word over the cap (a pasted address) is cut between characters. Never empty.
    private static func cut(_ word: Substring) -> [String] {
        guard word.unicodeScalars.count > maxSentenceScalars else { return [String(word)] }
        var chunks: [String] = []
        var chunk = ""
        var size = 0
        for character in word {
            for part in parts(of: character) {
                let count = part.unicodeScalars.count
                if size + count > maxSentenceScalars {
                    chunks.append(chunk)
                    chunk = ""
                    size = 0
                }
                chunk += part
                size += count
            }
        }
        if !chunk.isEmpty { chunks.append(chunk) }
        return chunks
    }

    /// A character, or for one longer than the cap (a run of combining marks), its scalars in runs that fit.
    private static func parts(of character: Character) -> [String] {
        let scalars = Array(character.unicodeScalars)
        guard scalars.count > maxSentenceScalars else { return [String(character)] }
        return stride(from: 0, to: scalars.count, by: maxSentenceScalars).map { start in
            var view = String.UnicodeScalarView()
            view.append(contentsOf: scalars[start..<min(start + maxSentenceScalars, scalars.count)])
            return String(view)
        }
    }
}
