import Foundation

public struct PracticeListening: Equatable, Sendable {
    public let terms: [String]
    public let reportPace: Bool

    public init(terms: [String] = [], reportPace: Bool = false) {
        self.terms = PracticeVocabulary(terms.joined(separator: "\n")).terms
        self.reportPace = reportPace
    }
}

public struct SpeechMark: Equatable, Sendable {
    public let words: String
    public let start: Int64
    public let end: Int64

    public init?(words: String, start: Int64, duration: Int64) {
        guard !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              start >= 0, duration > 0, duration < 600_000, start <= Int64.max - duration else { return nil }
        self.words = words
        self.start = start
        self.end = start + duration
    }
}

struct RehearsalTiming: Equatable {
    struct Passage: Equatable {
        let index: Int
        let words: String
        let startedAt: Double
        let pauseBefore: Double
    }

    let passages: [Passage]
    let duration: Double
    let speaking: Double
    let wordsPerMinute: Int
    let overlap: Bool

    init?(_ marks: [SpeechMark], overlap: Bool) {
        guard let first = marks.first, marks.count <= 6_000 else { return nil }
        var end = first.start
        var active: Int64 = 0
        var text: [String] = []
        var start = first.start
        var previous = start
        var wait: Int64 = 0
        var count = 0
        var pieces: [Passage] = []
        func finish() {
            pieces.append(Passage(index: pieces.count, words: text.joined(separator: " "),
                                  startedAt: Double(start - first.start) / 1_000,
                                  pauseBefore: Double(wait) / 1_000))
        }
        for mark in marks {
            guard mark.start >= previous, mark.end - first.start <= 3_600_000 else { return nil }
            let gap = max(0, mark.start - end)
            if gap >= 800 {
                finish()
                wait = gap
                text = []
                start = mark.start
            }
            previous = mark.start
            count += mark.words.split(whereSeparator: \.isWhitespace).count
            text.append(mark.words)
            active += max(0, mark.end - max(end, mark.start))
            end = max(end, mark.end)
        }
        finish()
        guard active > 0, count > 0 else { return nil }
        self.duration = Double(end - first.start) / 1_000
        self.speaking = Double(active) / 1_000
        self.wordsPerMinute = Int((Double(count) * 60_000 / Double(active)).rounded())
        self.overlap = overlap
        self.passages = pieces
    }
}

struct PracticeVocabulary: Equatable {
    private(set) var terms: [String] = []

    init(_ text: String) {
        var seen = Set<String>()
        for part in text.components(separatedBy: CharacterSet.newlines.union(CharacterSet(charactersIn: ","))) {
            let term = part.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let key = Self.key(term)
            guard !key.isEmpty, term.unicodeScalars.count <= 64, seen.insert(key).inserted else { continue }
            terms.append(term)
            if terms.count == 40 { return }
        }
    }

    static func key(_ text: String) -> String {
        text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    func matches(_ phrase: String) -> [String] {
        let words = " " + Self.key(phrase) + " "
        return terms.filter { words.contains(" " + Self.key($0) + " ") }
    }
}
