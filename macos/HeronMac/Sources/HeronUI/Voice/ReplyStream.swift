import Foundation

/// A reply cut into what can be said already while the rest is still being written, so an agent starts to answer
/// with its first sentence and not once the last one is there.
struct ReplyStream {
    private var pending = ""
    private var isInCode = false
    private var saidCharacters = 0
    /// Whether any of the reply has arrived.
    private(set) var hasText = false
    /// How often speech had been stopped when this reply began to be said. A later stop silences the rest of it.
    var stopsBefore: Int?

    mutating func add(_ chunk: String) {
        guard !chunk.isEmpty else { return }
        hasText = true
        pending += chunk
    }

    /// The finished sentences that were not given out yet, or everything left when nothing more comes for now (`flush`).
    /// Code blocks are left out: they are on screen.
    mutating func next(flush: Bool = false) -> String? {
        let end = flush ? pending.endIndex : Self.lastBoundary(in: pending)
        guard let end, end > pending.startIndex else { return nil }
        let piece = withoutCode(String(pending[..<end]))
        pending = String(pending[end...])
        guard saidCharacters < AudioOut.maxSpokenCharacters, !piece.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        saidCharacters += piece.count
        return piece
    }

    /// The place after the last sentence or line that is complete. A mark counts once a space follows it, and "1." starts
    /// a list item, not a new sentence.
    private static func lastBoundary(in text: String) -> String.Index? {
        var found: String.Index?
        var previous: Character = " "
        var beforePrevious: Character = " "
        for index in text.indices {
            let character = text[index]
            if character.isNewline {
                found = text.index(after: index)
            } else if character == " ", ".!?…".contains(previous), !(previous == "." && beforePrevious.isNumber) {
                found = text.index(after: index)
            }
            beforePrevious = previous
            previous = character
        }
        return found
    }

    /// Drops the lines of fenced code. A fence can open in one piece and close in a later one.
    private mutating func withoutCode(_ piece: String) -> String {
        guard isInCode || piece.contains("```") else { return piece }
        var kept: [Substring] = []
        for line in piece.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                isInCode.toggle()
            } else if !isInCode {
                kept.append(line)
            }
        }
        return kept.joined(separator: "\n")
    }
}
