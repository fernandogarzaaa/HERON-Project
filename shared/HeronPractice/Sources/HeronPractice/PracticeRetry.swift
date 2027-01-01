import Foundation

struct PracticeRetry: Sendable, Identifiable, Equatable {
    let session: String
    let revision: UInt64
    let line: Int
    let prompt: String
    let original: String
    var id: Int { line }
}

extension Practice {
    var retryChoices: [PracticeRetry] {
        guard let revision, !rubric.criteria.isEmpty else { return [] }
        return lines.indices.dropFirst().compactMap { index in
            let prompt = lines[index - 1]
            let answer = lines[index]
            guard !prompt.you, answer.you else { return nil }
            return PracticeRetry(session: id, revision: revision, line: index,
                                 prompt: prompt.text, original: answer.text)
        }
    }
}

struct PracticeComparison: Decodable, Sendable {
    struct Evidence: Decodable, Sendable {
        let id: String
        let original: String?
        let retry: String?
    }

    let id: String
    let revision: UInt64
    let line: Int
    let prompt: String
    let original: String
    let retry: String
    let criteria: [Evidence]

    func matches(_ question: PracticeRetry, text: String, rubric: PracticeRubric) -> Bool {
        func isQuote(_ quote: String?, in answer: String) -> Bool {
            guard let quote else { return true }
            return !quote.isEmpty && answer.contains(quote)
        }
        return id == question.session && revision == question.revision && line == question.line &&
            prompt == question.prompt && original == question.original && retry == text &&
            criteria.map(\.id) == rubric.criteria.map(\.id) &&
            criteria.allSatisfy { isQuote($0.original, in: original) && isQuote($0.retry, in: retry) }
    }
}
