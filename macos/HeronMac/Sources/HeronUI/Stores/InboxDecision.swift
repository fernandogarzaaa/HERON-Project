import HeronCore

enum InboxDecision: String, CaseIterable {
    case decide = "Decide"
    case clarify = "Clarify"
    case read = "Read"
    case unknown = "Unknown"
}

enum InboxEntry: Identifiable {
    case live(ApprovalRequest)
    case parked(ParkedApproval)
    case suggestion(Suggestion)
    case habit(HabitProposal)
    case delivered(InboxItem)
    case followUp(FollowUp)

    var id: InboxStore.Selection {
        switch self {
        case .live(let item): .live(item.id)
        case .parked(let item): .parked(item.id)
        case .suggestion(let item): .suggestion(item.id)
        case .habit(let item): .habit(item.id)
        case .delivered(let item): .delivered(item.id)
        case .followUp(let item): .followUp(item.id)
        }
    }

    var choice: (decision: InboxDecision, reason: String) {
        switch self {
        case .live: return (.decide, "A running job needs your approval.")
        case .parked: return (.decide, "A skipped step awaits your decision.")
        case .delivered: return (.read, "Delivered as a notice.")
        case .habit: return (.decide, "Save a schedule for later or dismiss the suggestion.")
        case .suggestion(let item) where item.isWaiting: return (.decide, "A step of this work needs your approval.")
        case .suggestion(let item):
            switch item.cardClass {
            case "run": return (.decide, "This offer can start a run.")
            case "direct": return (.read, "This offer asks for acknowledgment.")
            default: return (.unknown, "This offer has no recognized action type.")
            }
        case .followUp(let item):
            if item.maybeMe { return (.clarify, "Confirm who spoke in the call.") }
            switch item.side {
            case "mine": return (.decide, "Choose what to do about your commitment.")
            case "theirs" where item.isDue: return (.decide, "A follow-up is due.")
            case "theirs": return (.read, "You’re waiting for someone else.")
            default: return (.unknown, "The owner of this follow-up is unclear.")
            }
        }
    }
}

struct InboxDecisionSection: Identifiable {
    let decision: InboxDecision
    let entries: [InboxEntry]
    var id: InboxDecision { decision }
}

extension InboxStore {
    var includesFollowUps: Bool { byDecision && filter == .all }

    func decisionSections(followUps: [FollowUp]) -> [InboxDecisionSection] {
        var entries = [InboxEntry]()
        if showsWaiting {
            entries += approvals.live.map(InboxEntry.live)
            entries += approvals.parked.map(InboxEntry.parked)
            entries += waitingWork.map(InboxEntry.suggestion)
        }
        if showsDelivered {
            entries += habits.map(InboxEntry.habit)
            entries += offers.map(InboxEntry.suggestion)
            entries += items.map(InboxEntry.delivered)
        }
        if includesFollowUps {
            entries += followUps.filter { $0.state == "open" && $0.quietUntil == nil }.map(InboxEntry.followUp)
        }
        let groups = Dictionary(grouping: entries) { $0.choice.decision }
        return InboxDecision.allCases.compactMap { decision in
            groups[decision].map { InboxDecisionSection(decision: decision, entries: $0) }
        }
    }
}
