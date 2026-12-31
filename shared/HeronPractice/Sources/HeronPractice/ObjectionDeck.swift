import CryptoKit
import Foundation

struct ObjectionCard: Codable, Identifiable, Equatable, Sendable {
    enum Status: String, Codable { case fresh, repeatSoon, mastered }

    let id: UUID
    var objection: String
    var context: String
    var status: Status = .fresh

    init(id: UUID = UUID(), objection: String, context: String = "") throws {
        self.id = id
        self.objection = objection.trimmingCharacters(in: .whitespacesAndNewlines)
        self.context = context.trimmingCharacters(in: .whitespacesAndNewlines)
        guard valid else { throw CardIssue.length }
    }

    var valid: Bool {
        !objection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            objection.unicodeScalars.count <= 400 && context.unicodeScalars.count <= 400
    }

    func scriptedReply(to answer: String) -> String {
        let words = answer.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let question = words.contains("?") || words.range(
            of: #"^(?:who|what|when|why|how|where|would|could|can|is|are|do|does|which|tell me)\b"#,
            options: .regularExpression
        ) != nil
        guard question else {
            if words.unicodeScalars.contains(where: CharacterSet.decimalDigits.contains) {
                return "What would I see in a small trial that would back up that number?"
            }
            return "How would you address my concern about “\(objection)” in a first trial?"
        }
        let leadTime = #"lead[\s-]+time|advance\s+notice"#
        let duration = #"how\s+much\s+(?:longer|(?:more\s+)?(?:time|notice|\#(leadTime)))"#
        let fee = #"prices?|pricing|costs?|rates?|fees?"#
        let price = #"\#(fee)|(?:delivery|shipping)[\s-]+charges?|budget|spend|afford"#
        let delivery = #"(?:delivery|shipping)(?![\s-]+(?:\#(fee)|charges?)\b)"#
        let needsApproval = #"^(?:does|do)\b[^?.!]*\b(?:need|require)\s+(?:(?!(?:before|after|until|without|and|or|for)\b)[\w'’-]+\s+){0,3}approval"#
        let subjects = [
            (#"\b(?:\#(price)|money|expensive|much)\b"#,
             #"[$€£₱]|\b(?:\#(price)|usd|euros?|dollars?)\b"#,
             "I need to compare the full cost, including setup. Can you show me a smaller first step?"),
            (#"\b(?:when|deadline|schedule|\#(delivery)|deliver|timing|soon|long|start|\#(leadTime)|\#(duration))\b"#,
             #"\b(?:mon|tues|wednes|thurs|fri|satur|sun)day\b|\b(?:deadline|start|months?|weeks?|days?|hours?|minutes?|today|tomorrow|quarter|now)\b"#,
             "The timing is still open. What is the earliest date you can commit to?"),
            (#"\b(?:\#(needsApproval)|who|decides?|signs?|approves?|approval|decision)\b"#,
             #"\b(?:decides?|signs?|approves?|approval|decision|manager|director|owner|committee|board)\b"#,
             "I can review the proposal. We still need to confirm who can approve it."),
            (#"\b(?:proof|evidence|convince|sure|succeed|success|trust)\b"#,
             #"\b(?:proof|evidence|pilot|trial|reviews?|referrals?)\b"#,
             "I’d want a small trial with a clear success measure. What would you track?"),
        ]
        let matches = subjects.compactMap { pattern, clue, reply in
            words.range(of: pattern, options: .regularExpression).map { (start: $0.lowerBound, clue: clue, reply: reply) }
        }
        if let subject = matches.min(by: { $0.start < $1.start }) {
            if context.range(of: subject.clue, options: [.regularExpression, .caseInsensitive]) != nil { return context }
            return subject.reply
        }
        if words.hasPrefix("why"), !context.isEmpty { return context }
        return "I don’t have that detail. My concern is “\(objection)”. How would your answer change?"
    }
}

enum CardIssue: LocalizedError {
    case length, duplicate, full, unavailable, stale

    var errorDescription: String? {
        switch self {
        case .length: "Write an objection and optional context of up to 400 characters each."
        case .duplicate: "That objection is already in this deck."
        case .full: "This deck holds 64 cards. Remove a card to add another."
        case .unavailable: "The saved cards couldn’t be read. Your data hasn’t been replaced."
        case .stale: "These cards changed. Reload the deck before trying again."
        }
    }
}

struct ObjectionDeck: Codable, Equatable, Sendable {
    enum Change: Sendable {
        case save(ObjectionCard), mark(UUID, ObjectionCard.Status), remove(UUID)
    }

    private(set) var cards: [ObjectionCard] = []
    var active: [ObjectionCard] { cards.filter { $0.status != .mastered } }
    var valid: Bool {
        cards.count <= 64 && Set(cards.map(\.id)).count == cards.count && cards.allSatisfy(\.valid)
    }

    func applying(_ change: Change) throws -> Self {
        var next = self
        switch change {
        case .save(let card):
            guard card.valid else { throw CardIssue.length }
            guard !cards.contains(where: {
                $0.id != card.id && $0.objection.localizedCaseInsensitiveCompare(card.objection) == .orderedSame
            }) else { throw CardIssue.duplicate }
            if let index = cards.firstIndex(where: { $0.id == card.id }) {
                let previous = cards[index]
                if previous.objection == card.objection, previous.context == card.context { return self }
                next.cards[index] = card
            } else {
                guard cards.count < 64 else { throw CardIssue.full }
                next.cards.append(card)
            }
        case .mark(let id, let status):
            guard let index = cards.firstIndex(where: { $0.id == id }) else { throw CardIssue.stale }
            var card = next.cards.remove(at: index)
            card.status = status
            next.cards.append(card)
        case .remove(let id):
            guard let index = cards.firstIndex(where: { $0.id == id }) else { throw CardIssue.stale }
            next.cards.remove(at: index)
        }
        return next
    }
}

actor ObjectionArchive {
    static let local = ObjectionArchive()
    private let folder: URL?

    init(folder: URL? = nil) {
        if let folder {
            self.folder = folder
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            self.folder = support?.appendingPathComponent("HeronPractice", isDirectory: true)
        }
    }

    private func path(for owner: String) throws -> URL {
        guard let folder, !owner.isEmpty else { throw CardIssue.unavailable }
        let name = SHA256.hash(data: Data(owner.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(name + ".json")
    }

    func load(owner: String) throws -> ObjectionDeck {
        let url = try path(for: owner)
        do {
            let attributes = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard attributes.isRegularFile == true, attributes.isSymbolicLink != true,
                  let size = attributes.fileSize, size <= 512 * 1024 else { throw CardIssue.unavailable }
            let deck = try JSONDecoder().decode(ObjectionDeck.self, from: Data(contentsOf: url))
            guard deck.valid else { throw CardIssue.unavailable }
            return deck
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
            return ObjectionDeck()
        } catch {
            throw CardIssue.unavailable
        }
    }

    func apply(_ change: ObjectionDeck.Change, to current: ObjectionDeck, owner: String) throws -> ObjectionDeck {
        try Task.checkCancellation()
        guard try load(owner: owner) == current else { throw CardIssue.stale }
        let next = try current.applying(change)
        guard next != current else { return current }
        let url = try path(for: owner)
        if next.cards.isEmpty {
            try FileManager.default.removeItem(at: url)
            return next
        }
        var directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        let data = try JSONEncoder().encode(next)
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: url, options: .atomic)
        #endif
        return next
    }
}
