import Foundation
import HeronCore

/// Tells the owner, with a notification, that Heron stopped to ask something while they look at something else.
///
/// Each question is told once. Its notification goes away when the question is answered, here or on another device. One
/// that nobody answered in time moves to the Inbox, and its notification stays and leads there.
@MainActor
final class QuestionNotices {
    /// Where a notification leads.
    enum Place: Equatable { case live(ApprovalRequest), parked(Int), gone }

    private struct Question {
        var request: ApprovalRequest
        /// Its notification was posted.
        var told = false
        var parked: Int?
    }

    private let notifier: (any NotificationPosting)?
    /// Long enough for an answer that is given right away, on the Mac or the phone.
    private let grace: Duration
    /// Whether the owner has this question in front of them.
    private let isSeen: @MainActor (ApprovalRequest) -> Bool
    private var questions: [String: Question] = [:]

    init(notifier: (any NotificationPosting)?, grace: Duration, isSeen: @escaping @MainActor (ApprovalRequest) -> Bool) {
        (self.notifier, self.grace, self.isSeen) = (notifier, grace, isSeen)
    }

    static func identifier(_ id: String) -> String { "heron.question.\(id)" }

    /// What a job's step in the Inbox is called in its notification; the iPhone's notes use the same words.
    static func parkedQuestion(_ parked: Int) -> String { "parked-\(parked)" }

    /// The questions a reply is stopped at, as far as is known here.
    var live: Set<String> { Set(questions.filter { $0.value.parked == nil }.keys) }

    func asked(_ request: ApprovalRequest) {
        guard notifier != nil, questions[request.id] == nil else { return }
        questions[request.id] = Question(request: request)
        Task { [weak self, grace] in
            try? await Task.sleep(for: grace)
            self?.tell(request.id)
        }
    }

    private func tell(_ id: String) {
        guard let question = questions[id], question.parked == nil, !question.told, !isSeen(question.request) else { return }
        post(question.request, "Heron stopped here and waits for your answer. Click to see the question.")
    }

    /// Never what Heron wants to do: a notification stays on a screen that others may see.
    private func post(_ request: ApprovalRequest, _ body: String) {
        questions[request.id]?.told = true
        notifier?.post(OwnerNote(title: "\(request.asker ?? "Heron") needs your answer", body: body,
                                 identifier: Self.identifier(request.id), question: request.id, quiet: request.quiet))
    }

    /// Answered, or its reply was stopped.
    func ended(_ id: String) {
        guard let question = questions.removeValue(forKey: id), question.told else { return }
        notifier?.withdraw(Self.identifier(id))
    }

    /// Nobody answered in time. Whoever was not told yet hears it now.
    func parked(_ id: String, as parked: Int) {
        guard let question = questions[id] else { return }
        questions[id]?.parked = parked
        if !question.told, !isSeen(question.request) {
            post(question.request, "Nobody answered in time, so Heron went on without this step. It waits in your Inbox.")
        }
    }

    /// A step in the Inbox was allowed or dismissed.
    func parkedEnded(_ parked: Int) {
        for (id, question) in questions where question.parked == parked { ended(id) }
        notifier?.withdraw(Self.identifier(Self.parkedQuestion(parked)))
    }

    /// After events were missed: what is waiting now. `known` is what was live before it was asked for, so that a
    /// question asked in between is kept.
    func catchUp(_ now: [ApprovalRequest], known: Set<String>) {
        let waiting = Set(now.map(\.id))
        for id in known.subtracting(waiting) where questions[id]?.parked == nil { ended(id) }
        for request in now { asked(request) }
    }

    func place(of id: String) -> Place {
        if id.hasPrefix("parked-"), let parked = Int(id.dropFirst("parked-".count)) { return .parked(parked) }
        guard let question = questions[id] else { return .gone }
        return question.parked.map(Place.parked) ?? .live(question.request)
    }
}
