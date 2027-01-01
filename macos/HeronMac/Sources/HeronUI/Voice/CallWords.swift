import Foundation

/// Decides when a phrase said on a call is over. The recognizer only says what it has heard so far, so a phrase ends once
/// nothing was added to it for a moment. After a word that asks for more ("and", "because") it waits longer.
struct PhraseEnd {
    static let pauseMs: Int64 = 750
    static let unfinishedPauseMs: Int64 = 1_700
    private static let unfinished: Set<String> = ["a", "an", "and", "as", "at", "because", "but", "for", "from", "if", "in", "is", "like", "my", "of",
                                                  "on", "or", "so", "that", "the", "then", "to", "uh", "um", "when", "which", "with", "your"]

    private(set) var words = ""
    private var changedAtMs: Int64 = 0

    mutating func heard(_ text: String, atMs now: Int64) {
        guard text != words else { return }
        words = text
        changedAtMs = now
    }

    func isOver(atMs now: Int64) -> Bool {
        guard let last = CallWords.tokens(words).last else { return false }
        return now - changedAtMs >= (Self.unfinished.contains(last) ? Self.unfinishedPauseMs : Self.pauseMs)
    }

    mutating func reset() { self = PhraseEnd() }
}

/// What words heard on a call mean for the call itself. Nothing here can approve anything.
enum CallWords {
    /// Said while listening. They don't ask the agent to stop.
    private static let nods: Set<String> = ["ah", "aha", "cool", "hm", "hmm", "huh", "mhm", "mm", "nice", "oh", "ok", "okay", "right", "sure",
                                            "uh", "um", "wow", "yeah", "yep", "yes"]
    /// A thank-you. Like a nod, it asks for nothing.
    private static let thanks: Set<String> = ["cheers", "thank", "thanks", "you"]
    static let stops: Set<String> = ["be quiet", "hang on", "hold on", "no", "quiet", "stop", "wait"]
    private static let assents: Set<String> = ["absolutely", "ahead", "allow", "always", "approve", "approved", "confirm", "definitely", "do", "fine", "go",
                                               "good", "it", "once", "please", "sounds", "that", "that's"]
    private static let farewells: Set<String> = ["bye", "bye bye", "end call", "end the call", "goodbye", "hang up"]
    /// Without the echo canceller the agent's own voice comes back misheard, so more new words are needed to interrupt it.
    private static let newWordsWithoutEchoCancelling = 3

    /// Heron's voice can still be heard this long after it stopped.
    static let echoAfterMs: Int64 = 1_000

    static func tokens(_ text: String) -> [String] {
        text.lowercased().replacingOccurrences(of: "’", with: "'")
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'")).inverted)
            .filter { !$0.isEmpty }
    }

    /// Whether words heard while the agent speaks are the owner cutting in, and not the agent's own voice or a "yeah".
    static func interrupt(_ words: String, over said: [String], echoCancelled: Bool) -> Bool {
        let heard = tokens(words)
        let own = Set(said.flatMap(tokens))
        if stops.contains(heard.joined(separator: " ")), echoCancelled || !heard.allSatisfy(own.contains) { return true }
        let new = heard.filter { !own.contains($0) && !nods.contains($0) }
        if echoCancelled { return !new.isEmpty }
        let run = said.flatMap(tokens).joined()
        return new.filter { word in !run.contains(word) && !own.contains { isMisheard(word, as: $0) } }.count >= newWordsWithoutEchoCancelling
    }

    /// Whether a phrase is most likely the agent's own voice come back: it began before that voice had died away, and every
    /// word is one the agent just said, also when heard slightly wrong. With the echo canceller only a phrase that began
    /// while the voice could be heard counts, so an answer that repeats the question ("the second one") gets through.
    static func isEcho(_ words: String, of said: [String], beganMs: Int64, voiceEndedMs: Int64?, echoCancelled: Bool) -> Bool {
        guard let ended = voiceEndedMs, beganMs <= ended + (echoCancelled ? 0 : echoAfterMs) else { return false }
        let heard = tokens(words)
        let own = Set(said.flatMap(tokens))
        let run = said.flatMap(tokens).joined()
        return !heard.isEmpty && heard.allSatisfy { word in
            own.contains(word) || (word.count >= 5 && run.contains(word)) || own.contains { isMisheard(word, as: $0) }
        }
    }

    /// Whether `heard` is most likely `said` heard back wrong, as "meanings" is for "meetings": long words of about the same
    /// length, at most two letters apart.
    private static func isMisheard(_ heard: String, as said: String) -> Bool {
        let a = Array(heard), b = Array(said)
        guard min(a.count, b.count) >= 5, abs(a.count - b.count) <= 2 else { return false }
        var row = Array(0...b.count)
        for i in a.indices {
            var diagonal = row[0]
            row[0] = i + 1
            for j in b.indices {
                let next = min(row[j + 1] + 1, row[j] + 1, diagonal + (a[i] == b[j] ? 0 : 1))
                diagonal = row[j + 1]
                row[j + 1] = next
            }
        }
        return row[b.count] <= 2
    }

    /// "Sure, go ahead": a yes and nothing else. While an approval is on screen it can't be the answer, and sending it on would
    /// only end the work that waits.
    static func isAssent(_ words: String) -> Bool {
        let heard = tokens(words)
        return !heard.isEmpty && heard.allSatisfy { nods.contains($0) || assents.contains($0) }
    }

    /// "Okay, thanks": nods and thanks and nothing else. Sent on while the agent works, it would end the work.
    static func isNodOrThanks(_ words: String) -> Bool {
        let heard = tokens(words)
        return !heard.isEmpty && heard.allSatisfy { nods.contains($0) || thanks.contains($0) }
    }

    /// "Goodbye", "hang up", alone or with the agent's name.
    static func hangsUp(_ words: String, agent: String) -> Bool {
        let name = Set(tokens(agent))
        return farewells.contains(tokens(words).filter { !name.contains($0) }.joined(separator: " "))
    }
}

// A single utterance can start over the character's voice, stop playback, then be corrected
// by the recognizer. Remember the overlap through the final phrase, including a delayed goodbye.
enum PracticeHearing {
    case listening, muted, overlapping, interrupted

    enum Playback { case quiet, speaking, justFinished }
    enum Action { case ignore, hear, interrupt }

    mutating func consider(_ words: String, agent: String, playback: Playback, over said: [String], echoCancelled: Bool) -> Action {
        guard self != .muted, !words.isEmpty else { return .ignore }
        if self == .listening {
            switch playback {
            case .quiet: return .hear
            case .speaking: self = .overlapping
            case .justFinished: break
            }
        }
        if CallWords.hangsUp(words, agent: agent) {
            let name = Set(CallWords.tokens(agent))
            let farewell = Set(CallWords.tokens(words)).subtracting(name)
            if said.contains(where: { farewell.isSubset(of: CallWords.tokens($0)) }) { return .ignore }
        } else if self == .overlapping {
            guard CallWords.interrupt(words, over: said, echoCancelled: echoCancelled) else { return .ignore }
        } else if self == .listening, !echoCancelled {
            let echo = Set(said.flatMap(CallWords.tokens))
            if CallWords.tokens(words).allSatisfy(echo.contains) { return .ignore }
        }
        guard self == .overlapping else { return .hear }
        self = .interrupted
        return .interrupt
    }
}
