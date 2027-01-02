import Foundation
import Observation
import HeronCore

/// How a store's data is loading. Lists show skeleton rows only after 300 ms (the view decides),
/// so the store just reports `loading`.
public enum LoadState: Equatable, Sendable {
    case idle, loading, loaded
    case failed(String)

    /// Where a load that didn't finish leaves the page. One the app called off, because the page closed or asked
    /// again, has nothing to tell the owner: the page just reads again when it next opens.
    static func after(_ error: Error) -> LoadState { calledOff(error) ? .idle : .failed(describe(error)) }
}

func describe(_ error: Error) -> String { error.localizedDescription }

/// The app itself stopped the request, so nothing went wrong.
func calledOff(_ error: Error) -> Bool { error is CancellationError || (error as? URLError)?.code == .cancelled }

// MARK: Chat

public struct ChatStep: Identifiable, Equatable, Sendable {
    public enum Status: Equatable, Sendable { case running, done, failed, waiting, movedToInbox }
    public var id: String
    public var name: String
    public var sentence: String
    public var status: Status
    public var durationMs: Int?
    /// Read outside content: shows the violet "Outside content" tag.
    public var untrusted: Bool
}

public enum ChatErrorAction: Equatable, Sendable {
    case copyCommand(String)
    case tryAgain
    case continueUntested(provider: String, version: String)
    case modelSettings
    case stopReply
    case chooseFolder
    case showCause
}

/// An error under a reply: a `dangerSoft` card with a title, text and actions. The text comes from the
/// event's `code`, never a generic "Something went wrong".
public struct ChatErrorCard: Equatable, Sendable {
    public var title: String
    public var text: String
    public var actions: [ChatErrorAction]

    /// Under a reply the core never finished (`interrupted`): it was stopped, ended in an error, or the core
    /// restarted while it ran. The core can't tell which, so neither does the card.
    public static let cutOff = ChatErrorCard(title: "This reply didn't finish",
                                             text: "It was stopped, or Heron's core restarted before it was done. Send your message again to carry on.",
                                             actions: [.tryAgain])

    /// The core is down and starting it again for this message failed. The details stay on the
    /// "Heron's core stopped" card, behind its Copy button.
    public static let coreStopped = ChatErrorCard(title: "Heron's core isn't running",
                                                  text: "It stopped and didn't start again. Your message is kept in the box. Try again, or restart the core from the card at the top of the window.",
                                                  actions: [.tryAgain])

    /// The card for a failed reply. The core says what failed in `code`; the message text is shown, never
    /// searched, so a hint inside it ("If OpenCode is logged out: …") can't turn into the wrong card.
    /// `login` is only ever a command that runs as is; `hint` says how to sign in, in words.
    public static func from(message: String, code: String?, provider: String?, version: String?, login: String? = nil, hint: String? = nil, agentName: String = "Heron") -> ChatErrorCard {
        switch code {
        case "cli_logged_out":
            let cli = provider ?? "The model's CLI"
            guard let login, !login.isEmpty else {
                let how = hint.map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
                let text = how.map { "To sign in: \($0). Then send your message again, or pick another model in Settings." }
                    ?? "Sign in to it in Terminal, then send your message again, or pick another model in Settings."
                return ChatErrorCard(title: "\(cli) is logged out", text: text, actions: [.modelSettings, .tryAgain])
            }
            // Claude Code and Codex: Settings has a Sign in button for them.
            if ["claude auth login", "codex login"].contains(login) {
                return ChatErrorCard(title: "\(cli) is logged out",
                                     text: "Press Sign in next to it in Settings › AI accounts, then send your message again.",
                                     actions: [.modelSettings, .tryAgain])
            }
            return ChatErrorCard(title: "\(cli) is logged out",
                                 text: "Run `\(login)` in Terminal, then send your message again.",
                                 actions: [.copyCommand(login), .tryAgain])
        case "cli_version_untested":
            let v = version ?? "this version", p = provider ?? "the CLI"
            return ChatErrorCard(title: "Untested version \(v) of \(p)",
                                 text: "Heron hasn't tested \(v). Nothing ran. Continue with \(v), or go back to a tested version.",
                                 actions: [.continueUntested(provider: p, version: v), .modelSettings])
        case "workspace_refused":
            return ChatErrorCard(title: "Heron can't work in that folder",
                                 text: "That folder holds secrets, so Heron refuses it in every mode. Choose another working folder.",
                                 actions: [.chooseFolder])
        case "risk_notice_not_accepted":
            return ChatErrorCard(title: "Read the risk notice first",
                                 text: "Heron starts nothing until you accept the current risk notice.", actions: [])
        case "session_busy":
            return ChatErrorCard(title: "\(agentName) is still working on this conversation",
                                 text: "Your message is kept in the box. Send it when \(agentName) finishes, or stop the current reply.",
                                 actions: [.stopReply])
        default:
            return ChatErrorCard(title: message, text: "\(agentName) stopped this reply.", actions: [.tryAgain])
        }
    }
}

/// What Delete N asks before it deletes. A pinned conversation in the selection is kept unless the owner says otherwise.
public struct BulkDeletePlan: Equatable, Sendable {
    public var ids: [String]
    public var pinnedIDs: [String]
    public var pinnedCount: Int { pinnedIDs.count }
    /// The ones the safe default deletes.
    public var unpinnedCount: Int { ids.count - pinnedIDs.count }

    static func noun(_ n: Int) -> String { n == 1 ? "1 conversation" : "\(n) conversations" }
    public var title: String { "Delete \(Self.noun(unpinnedCount))?" }
    public var buttonTitle: String { "Delete \(Self.noun(unpinnedCount))" }
    public var includingPinnedTitle: String { "Delete \(Self.noun(ids.count)), including \(pinnedCount) pinned" }
    public var message: String {
        var text = "This deletes \(unpinnedCount == 1 ? "it" : "them") and everything in \(unpinnedCount == 1 ? "it" : "them"). It can't be undone."
        if pinnedCount > 0 { text += " \(pinnedCount) pinned \(pinnedCount == 1 ? "conversation is" : "conversations are") left out unless you choose to include them." }
        return text
    }
}

/// What a bulk delete did, one list per outcome.
public struct BulkDeleteResult: Equatable, Sendable {
    public var deleted: [String] = []
    /// A 409: the reply is still running. Reported, not retried.
    public var keptRunning: [String] = []
    public var skippedPinned: [String] = []
    public var failed: [String: String] = [:]
}

public enum SelectionExtent: Sendable { case toggle, range, only }

public struct ChatMessage: Identifiable, Equatable, Sendable {
    public enum Role: Equatable, Sendable { case user, assistant }
    public var id: String
    public var role: Role
    public var text: String
    public var steps: [ChatStep]
    public var finished: Bool
    public var error: ChatErrorCard?
    /// The passages from the owner's files that the text cites as `[1]`, `[2]`.
    public var sources: [FileSource] = []
    /// What Heron did on an "Always allow" answer, or that one wasn't kept. Shown under the reply while the conversation is open.
    public var notes: [String] = []
    /// How much of `text` came before the last step. What follows is the part that `done` gives again, with its sources.
    var settledCharacters = 0
    /// The stream joins a team member's post and the following system notice in one message.
    var teamPostLength: Int? = nil

    /// The text to show. While it is still being written, Heron's marks for sources are left out.
    public var shownText: String { finished ? text : FileMarks.removed(from: text, live: true) }
}

@MainActor
@Observable
public final class ChatStore {
    public let client: any CoreClientProtocol
    @ObservationIgnored private let now: () -> Date

    public private(set) var sessions: [SessionSummary] = []
    /// Shown under "Archived" in the sidebar once opened.
    public private(set) var archivedSessions: [SessionSummary] = []
    public private(set) var showsArchived = false
    /// Select mode in the sidebar: rows toggle in and out of `selectedIDs` instead of opening.
    public private(set) var isSelecting = false
    public private(set) var selectedIDs: Set<String> = []
    @ObservationIgnored private var selectionAnchor: String?
    /// One line about the last bulk delete, shown under the list.
    public private(set) var bulkDeleteSummary: String?
    /// The last sidebar action that failed (rename, pin, archive, delete), shown under the list.
    public private(set) var sessionActionError: String?
    public private(set) var currentSessionID: String?
    public private(set) var projectID: Int?
    public private(set) var projectError: String?
    private var projectBindingKnown = true
    /// The project each conversation still has to get before its first message goes out. An entry goes only once the core has it.
    @ObservationIgnored private var owedProjects: [String: Int] = [:]
    private var changingProject: Int?
    public var isChangingProject: Bool { changingProject == openings }
    /// Waiting messages taken back while another conversation was open, for the box of their own.
    @ObservationIgnored private var takenBack: [String: String] = [:]
    public private(set) var messages: [ChatMessage] = []
    /// The team at work in this conversation, when it is a team chat.
    public private(set) var team: TeamInfo?
    /// What the owner sent to a working team, until the team's stream repeats it.
    @ObservationIgnored private var sentToTeam: [String] = []
    public var composer = ""
    /// A draft that steps aside, with its files, while words from another page go first. It comes back once they are sent.
    @ObservationIgnored private var draftAside = ""
    @ObservationIgnored private var filesAside: [SharedItem] = []
    /// What goes with the next message: pictures, recordings and documents.
    public private(set) var attachments: [SharedItem] = []
    /// Files being read now.
    public private(set) var readingAttachments = 0
    @ObservationIgnored private var attachmentBatch = 0
    public private(set) var attachmentError: String?
    /// What the owner sent while Heron was replying and Heron has not read yet, oldest first.
    public private(set) var waiting: [WaitingMessage] = []
    /// Reads one file. Tests pass their own.
    @ObservationIgnored public var readAttachment: @Sendable (URL) async throws -> SharedItem = { try await AttachmentReader.read($0) }
    var mainAgentName = "Heron"
    /// What the owner, or a button that says who it is for, chose since this conversation was opened. Nil is Heron.
    private var chosenAgent: NamedAgent?
    private var agentIsChosen = false
    /// Who the open conversation belongs to, as the core says, and the agents there are.
    private var conversationAgentID: String?
    private var knownAgents: [NamedAgent] = []
    /// Counts the choices, so a conversation that finishes loading does not undo one.
    @ObservationIgnored private var agentChoices = 0
    /// The composer chip: the choice, or else the open conversation's agent.
    private var selectedAgent: NamedAgent? {
        agentIsChosen ? chosenAgent : knownAgents.first { $0.id == conversationAgentID && !$0.isDefault }
    }
    /// The conversation's agent was removed: naming nobody keeps a message where it is.
    private var conversationAgentIsGone: Bool {
        !agentIsChosen && selectedAgent == nil && (conversationAgentID ?? NamedAgent.defaultID) != NamedAgent.defaultID
    }
    public var selectedAgentID: String { selectedAgent?.id ?? NamedAgent.defaultID }
    public var selectedAgentName: String { selectedAgent?.name ?? mainAgentName }
    public private(set) var isRunning = false
    /// Between Stop and the core's answer: the Stop button is disabled so a second click sends nothing more.
    private var pendingStop: UUID?
    public var isStopping: Bool { pendingStop != nil }
    /// The live approval for the open conversation: shows the sheet.
    public private(set) var liveApproval: ApprovalRequest? {
        didSet { if liveApproval?.id != oldValue?.id { answerProblem = nil } }
    }
    /// Why the last answer to `liveApproval` did not arrive. The sheet stays open and says it.
    public private(set) var answerProblem: String?
    /// What outside content the conversation has read, once known. Non-nil means the violet chip shows.
    public private(set) var outsideSource: String?
    public private(set) var isOutsideContent = false
    /// The open conversation follows a job or a bot someone else wrote.
    public private(set) var isBorrowed = false
    /// A scheduled or automation transcript. The composer is hidden; sending is refused.
    public private(set) var readOnlyTranscript = false
    /// The banner above a scheduled transcript.
    public static let scheduledTranscriptNote = "This is a scheduled run's transcript. It's read-only, so a message here doesn't mix into the job's history."
    /// "Answered from your phone", shown for 3 seconds after an approval was answered elsewhere.
    public private(set) var answeredElsewhere = false
    /// A composer-level error (busy, risk notice).
    public private(set) var textModel: String?
    public private(set) var continuation: TextOffer?
    public private(set) var textPreview: TextOffer?
    public private(set) var textPending = false
    private var quotedMessage: String?

    public private(set) var composerError: ChatErrorCard?
    public private(set) var needsRiskNotice = false
    public private(set) var loadState: LoadState = .idle
    /// Why the conversation the owner clicked did not open.
    public private(set) var openError: String?
    /// Why the list of conversations could not be read.
    public private(set) var sessionsError: String?

    private static let approvalStepPrefix = "approval-"
    /// What the events wait for: a send's answer, or a conversation being read. They go on once nothing holds them.
    @ObservationIgnored private var holds: Set<Int> = []
    @ObservationIgnored private var lastHold = 0
    /// Counts `open` and `startNewConversation`, so a slow answer never replaces what was chosen after it.
    private var openings = 0
    private var openingID: String?
    private var submitting: Int?
    private var readyToSubmit: Bool { submitting != openings && openingID == nil && !isChangingProject }
    /// What one message sent, so "Try again" under its reply sends the same again.
    private struct Submission {
        var text: String
        var title: String?
        var shared: [SharedItem] = []
        var agent: String
        var agentName: String?
        /// The core is told the agent. Otherwise it keeps the conversation's own, or reads an "@Name".
        var named = true
    }
    /// By the owner's message in the transcript, until its reply is done.
    @ObservationIgnored private var submissions: [ChatMessage.ID: Submission] = [:]
    /// A message that did not go out and is not in the box. The composer's card sends it again.
    @ObservationIgnored private var unsent: Submission?
    /// A reply that was under way when its conversation was opened: the words so far are missing.
    @ObservationIgnored private var joined: JoinedReply?
    @ObservationIgnored private var teamSnapshotThrough = 0
    @ObservationIgnored private var teamRead: UUID?
    @ObservationIgnored private var teamSpeaker: String?
    private struct JoinedReply {
        /// What the transcript already had of the reply.
        var base: String
        /// Heron went on to another step since, so the final words alone don't complete the reply.
        var needsReload = false
    }
    /// The run this conversation is waiting on, once known. The end of an earlier run (its `run_end` comes
    /// after the core has learned from it, which can be well into the next turn) must not end this one.
    @ObservationIgnored public private(set) var currentRunID: String? {
        didSet { if currentRunID != oldValue { clearStop() } }
    }
    /// The agent each recent run was started with, so its reply is read in that agent's voice.
    @ObservationIgnored private var runAgents: [(runID: String, agent: String, name: String?)] = []
    /// Events that arrived while `sendMessage` was in flight. The core starts the run before it answers
    /// `/api/chat`, so a fast reply can come before the turn's messages exist; they are replayed in order.
    @ObservationIgnored private var heldEvents: [CoreEvent] = []
    /// Where an approval goes when a held event turns out to belong to another conversation (the Inbox feed).
    @ObservationIgnored public var onOtherApproval: ((CoreEvent) -> Void)?
    /// Where an approval goes when the owner leaves the conversation that waits on it (the Inbox feed).
    @ObservationIgnored public var onApprovalLeft: ((ApprovalRequest) -> Void)?
    @ObservationIgnored private var stepStarts: [String: Date] = [:]
    @ObservationIgnored private var locallyAnswered: Set<String> = []

    /// Makes the conversation a first typed message goes to, when it should have its own copy of a project. Nil: an ordinary one.
    /// Who leads the work in the conversation that the next message starts, and its check.
    public var chosenWork: WorkChoice?
    @ObservationIgnored public var startInCopy: (@MainActor (_ words: String) async throws -> String?)?

    public init(client: any CoreClientProtocol, now: @escaping () -> Date = Date.init) {
        self.client = client
        self.now = now
    }

    public var title: String {
        if let listed = sessions.first(where: { $0.id == currentSessionID }) { return listed.title }
        // A scheduled run is not in the list, so its name comes from the conversation itself.
        if let opened, opened.id == currentSessionID, !opened.title.isEmpty { return opened.title }
        return "New conversation"
    }
    private var opened: (id: String, title: String, isTeam: Bool)?

    var hasTeamTranscript: Bool {
        team != nil || (opened?.id == currentSessionID && opened?.isTeam == true)
    }

    /// The owner's own conversations: not heard at the desk, and not a run of Heron's own (Activity lists those).
    public var conversations: [SessionSummary] { sessions.filter { !$0.isHeardAtTheDesk && !$0.isHeronsOwnRun } }
    /// Talk and hands-free sessions. They are outside content and stay out of the owner's conversations.
    public var heardAtDesk: [SessionSummary] { sessions.filter(\.isHeardAtTheDesk) }
    public var canSend: Bool { readyToSubmit && !readOnlyTranscript && (!composer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty) && readingAttachments == 0 && (!isRunning || hasTeamTranscript || addsToReply) && liveApproval == nil }
    /// Files are in the box, and they can only go once the reply under way is done.
    public var filesWaitForTheReply: Bool { isRunning && !hasTeamTranscript && !attachments.isEmpty }
    /// What is in the box can go to the reply under way.
    public var addsToReply: Bool { isRunning && !hasTeamTranscript && currentSessionID != nil && attachments.isEmpty }

    /// The composer chip. Sending names a chosen agent, which beats an `@Name` at the start of the message.
    public func select(_ agent: NamedAgent) {
        if agent.isDefault { mainAgentName = agent.name }
        chosenAgent = agent.isDefault ? nil : agent
        agentIsChosen = true
        agentChoices += 1
    }

    public func selectMainAgent() {
        chosenAgent = nil
        agentIsChosen = true
        agentChoices += 1
    }

    /// Keep the chip on a listed agent. An archived choice is dropped.
    public func keepSelection(among agents: [NamedAgent]) {
        if let main = agents.first(where: \.isDefault) { mainAgentName = main.name }
        knownAgents = agents
        if let current = chosenAgent {
            chosenAgent = agents.first { $0.id == current.id }
            if chosenAgent == nil { agentIsChosen = false }
        }
    }

    /// The owner may pick a different agent for the next turn while this one is still replying.
    public var replyAgentName: String {
        if hasTeamTranscript { return "the team" }
        guard let run = currentRunID, let speaker = runAgents.last(where: { $0.runID == run }) else { return selectedAgentName }
        return speaker.agent == NamedAgent.defaultID ? mainAgentName : speaker.name ?? selectedAgentName
    }

    /// Only a team system post has this exact heading. Member headings include their role.
    func teamNotice(for message: ChatMessage) -> (memberPost: String, name: String, body: String)? {
        guard hasTeamTranscript, message.role == .assistant else { return nil }
        let heading = "**Heron**\n\n"
        let boundary = message.teamPostLength ?? 0
        guard message.text.dropFirst(boundary).hasPrefix(heading) else { return nil }
        let shown = message.shownText
        let post = shown.dropFirst(boundary)
        guard post.hasPrefix(heading) else { return nil }
        return (String(shown.prefix(boundary)), mainAgentName, String(post.dropFirst(heading.count)))
    }

    /// The composer's placeholder while a run waits for an answer.
    public var composerPlaceholder: String {
        if liveApproval != nil { return hasTeamTranscript ? "The team is waiting for your answer above." : "\(replyAgentName) is waiting for your answer above." }
        if hasTeamTranscript { return "Message the team, or @name" }
        return isRunning ? "Add something while \(replyAgentName) works" : "Ask \(selectedAgentName) anything"
    }

    /// When Heron gets to a waiting message, in words.
    public nonisolated static func note(on message: WaitingMessage, agentName: String = "Heron") -> String {
        if message.held { return "Not sent: the reply it waited for ended early" }
        return message.when == .now ? "\(agentName) reads this at its next step" : "\(agentName) answers this after its reply"
    }

    /// "Thinking. Esc stops Heron." until a step or text shows, then the latest step ("Reading your calendar…").
    public var runStatusLine: String? {
        guard isRunning, let last = messages.last, last.role == .assistant, last.text.isEmpty else { return nil }
        if let step = last.steps.last(where: { $0.status == .running }) { return step.sentence }
        if let team, let turn = team.turn, team.members.indices.contains(turn) { return "\(team.members[turn].name) is working. Esc stops the team." }
        return thinkingLine
    }

    var thinkingLine: String { "Thinking. Esc stops \(replyAgentName)." }

    public func loadSessions() async {
        do {
            sessions = try await client.sessions(includeScheduled: false)
            sessionsError = nil
            // With nothing left in the list, the sidebar needs to know whether there is an archive to offer.
            if conversations.isEmpty, !showsArchived { await loadArchived() }
        } catch { if !calledOff(error) { sessionsError = describe(error) } }
    }

    // MARK: Sidebar actions

    public func toggleArchived() async {
        showsArchived.toggle()
        if showsArchived { await loadArchived() }
    }

    // MARK: Select mode and bulk delete

    /// The section also holds the way to the archive, Done, and what went wrong, so it stays while any of those is needed.
    public var showsConversations: Bool {
        !conversations.isEmpty || showsArchived || !archivedSessions.isEmpty || isSelecting
            || sessionActionError != nil || sessionsError != nil || bulkDeleteSummary != nil
    }
    /// How many rows a sidebar list shows before "Show all".
    public static let sidebarLimit = 8
    public var showsAllConversations = false
    public var showsAllDesk = false
    /// The desk conversations the sidebar draws.
    public var sidebarDeskConversations: [SessionSummary] { isSelecting || showsAllDesk ? heardAtDesk : Array(heardAtDesk.prefix(Self.sidebarLimit)) }
    /// The sidebar's rows in order. Select mode lists every conversation, not just the first eight.
    public var sidebarConversations: [SessionSummary] { isSelecting || showsAllConversations ? conversations : Array(conversations.prefix(Self.sidebarLimit)) }
    /// What a click can select, in the order the sidebar draws it.
    public var selectableIDs: [String] { sidebarConversations.map(\.id) + (showsArchived ? archivedSessions.map(\.id) : []) + sidebarDeskConversations.map(\.id) }

    public func beginSelecting() { isSelecting = true }

    public func endSelecting() {
        isSelecting = false
        selectedIDs = []
        selectionAnchor = nil
    }

    /// ⌘-click toggles one row, Shift-click takes the rows between the last click and this one. Either starts Select mode.
    public func select(_ id: String, extend: SelectionExtent) {
        isSelecting = true
        let order = selectableIDs
        switch extend {
        case .toggle:
            if selectedIDs.contains(id) { selectedIDs.remove(id) } else { selectedIDs.insert(id) }
            selectionAnchor = id
        case .only:
            selectedIDs = [id]
            selectionAnchor = id
        case .range:
            guard let anchor = selectionAnchor, let a = order.firstIndex(of: anchor), let b = order.firstIndex(of: id) else {
                selectedIDs.insert(id)
                selectionAnchor = id
                return
            }
            selectedIDs.formUnion(order[min(a, b)...max(a, b)])
        }
    }

    public func selectAllVisible() { isSelecting = true; selectedIDs = Set(selectableIDs) }

    private func isPinned(_ id: String) -> Bool {
        (sessions + archivedSessions).first { $0.id == id }?.pinned ?? false
    }

    /// What Delete N shows. Nil when nothing is selected, or only pinned ones are and the safe default would delete none.
    public var bulkDeletePlan: BulkDeletePlan? {
        let order = selectableIDs.filter { selectedIDs.contains($0) }
        guard !order.isEmpty else { return nil }
        return BulkDeletePlan(ids: order, pinnedIDs: order.filter(isPinned))
    }

    /// Deletes each id in turn through `DELETE /api/sessions/{id}`. Pinned ones are skipped unless `includingPinned`.
    /// A conversation still replying answers 409: it is kept, named in the result, and not retried.
    @discardableResult
    public func bulkDelete(ids: [String], includingPinned: Bool = false) async -> BulkDeleteResult {
        var result = BulkDeleteResult()
        for id in ids {
            if !includingPinned && isPinned(id) { result.skippedPinned.append(id); continue }
            do {
                try await client.deleteSession(id: id)
                result.deleted.append(id)
            } catch CoreError.sessionBusy {
                result.keptRunning.append(id)
            } catch {
                result.failed[id] = describe(error)
            }
        }
        selectedIDs.subtract(result.deleted)
        if selectedIDs.isEmpty { endSelecting() }
        bulkDeleteSummary = Self.summary(of: result)
        await loadSessions()
        if showsArchived { await loadArchived() }
        if let open = currentSessionID, result.deleted.contains(open) { startNewConversation() }
        return result
    }

    private static func summary(of r: BulkDeleteResult) -> String {
        var parts = ["Deleted \(BulkDeletePlan.noun(r.deleted.count))."]
        if !r.keptRunning.isEmpty {
            parts.append("\(r.keptRunning.count) \(r.keptRunning.count == 1 ? "is" : "are") still replying and \(r.keptRunning.count == 1 ? "was" : "were") kept: stop \(r.keptRunning.count == 1 ? "it" : "them") first.")
        }
        if !r.skippedPinned.isEmpty { parts.append("\(r.skippedPinned.count) pinned \(r.skippedPinned.count == 1 ? "was" : "were") kept.") }
        if !r.failed.isEmpty { parts.append("\(r.failed.count) could not be deleted: \(r.failed.values.sorted().first ?? "").") }
        return parts.joined(separator: " ")
    }

    public func loadArchived() async {
        do { archivedSessions = try await client.archivedSessions() } catch { if !calledOff(error) { sessionActionError = describe(error) } }
    }

    /// Returns false, with the reason in `sessionActionError`, when the name was refused.
    @discardableResult
    public func rename(_ id: String, to title: String) async -> Bool {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { sessionActionError = "A conversation needs a name."; return false }
        return await updateSession { try await $0.updateSession(id: id, title: name, pinned: nil, archived: nil) }
    }

    public func setPinned(_ id: String, _ pinned: Bool) async {
        await updateSession { try await $0.updateSession(id: id, title: nil, pinned: pinned, archived: nil) }
    }

    public func setArchived(_ id: String, _ archived: Bool) async {
        await updateSession { try await $0.updateSession(id: id, title: nil, pinned: nil, archived: archived) }
    }

    /// Deletes the conversation for good (the sidebar asks first). The open conversation gives way to a new one.
    public func delete(_ id: String) async {
        await updateSession {
            do { try await $0.deleteSession(id: id) } catch CoreError.sessionBusy {
                throw CoreError.failed("Stop the running reply before deleting this conversation.")
            }
        }
        if id == currentSessionID, !sessions.contains(where: { $0.id == id }), sessionActionError == nil { startNewConversation() }
    }

    @discardableResult
    private func updateSession(_ change: (any CoreClientProtocol) async throws -> Void) async -> Bool {
        do {
            try await change(client)
            sessionActionError = nil
        } catch {
            sessionActionError = describe(error)
            return false
        }
        await loadSessions()
        if showsArchived { await loadArchived() }
        return true
    }

    /// The conversation on screen, or the one on its way there.
    public var openOrOpeningID: String? { openingID ?? currentSessionID }

    public var acceptsTextRequest: Bool {
        readyToSubmit && !readOnlyTranscript && projectBindingKnown && projectID == nil && !hasTeamTranscript
            && selectedAgentID == NamedAgent.defaultID && chosenWork == nil && !isRunning && liveApproval == nil
            && !isBorrowed && !isOutsideContent && attachments.isEmpty && readingAttachments == 0 && waiting.isEmpty
    }

    public func refreshTextOffer() async {
        let opening = openings
        let session = currentSessionID
        let status = try? await client.textAvailability(session: session)
        guard !Task.isCancelled, opening == openings, session == currentSessionID else { return }
        textModel = status?.model
        continuation = status?.offer
    }

    public func reviewTextRequest() async {
        let body = composer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard acceptsTextRequest, !body.isEmpty, let model = textModel else { return }
        let opening = openings
        submitting = opening
        defer { if submitting == opening { submitting = nil } }
        do {
            let offer = try await client.textQuote(session: currentSessionID, message: body, model: model)
            guard opening == openings, body == composer.trimmingCharacters(in: .whitespacesAndNewlines), offer.model == textModel else { return }
            quotedMessage = body
            textPreview = offer
            composerError = nil
        } catch {
            guard opening == openings else { return }
            composerError = ChatErrorCard(title: describe(error), text: "No text was sent to Claude.", actions: [])
        }
    }

    public func dismissTextReview() {
        quotedMessage = nil
        textPreview = nil
    }

    public func confirmTextRequest(_ offer: TextOffer) async {
        let first = offer == textPreview
        let body = composer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard acceptsTextRequest, offer.model == textModel, now().timeIntervalSince1970 < offer.expires,
              first ? (quotedMessage == body && !body.isEmpty) : (offer == continuation && body.isEmpty) else {
            dismissTextReview()
            return
        }
        let opening = openings
        let draft = composer
        let session = currentSessionID
        submitting = opening
        textPending = true
        composerError = nil
        continuation = nil
        dismissTextReview()
        defer {
            if submitting == opening { submitting = nil }
            if opening == openings { textPending = false }
        }
        do {
            let receipt = try await client.confirmText(session: session, message: first ? body : nil, check: offer.check)
            guard opening == openings, session == currentSessionID else { return }
            if first { takeOut(draft) }
            await open(id: receipt.sessionId)
            guard currentSessionID == receipt.sessionId else { return }
            if receipt.paused && !receipt.available {
                composerError = ChatErrorCard(title: "The answer stopped early", text: "The provider or your current limits prevent another request. The partial answer is saved.", actions: [])
            }
            await refreshTextOffer()
            await loadSessions()
        } catch {
            guard opening == openings else { return }
            composerError = ChatErrorCard(title: describe(error), text: "Check this chat and Usage. Charges may apply. Heron won’t retry.", actions: [])
        }
    }

    private func leaveTextRequest() {
        textPending = false
        continuation = nil
        dismissTextReview()
    }

    public func open(id: String, readOnly: Bool? = nil) async {
        leaveTextRequest()
        loadState = .loading
        openings += 1
        let opening = openings
        openingID = id
        let choices = agentChoices
        // What Heron says while the conversation is read is added to it once it is here.
        let hold = holdEvents()
        defer {
            if opening == openings { openingID = nil }
            release(hold)
        }
        do {
            let detail = try await client.session(id: id)
            var project: Int?
            var projectProblem: String?
            do {
                project = try await IntelligenceStore(client: client).conversationProject(session: id)
            } catch { projectProblem = describe(error) }
            guard opening == openings else { return }
            leaveApproval()
            if !detail.messages.isEmpty { owedProjects[id] = nil }
            projectID = owedProjects[id] ?? project
            projectBindingKnown = projectProblem == nil && owedProjects[id] == nil
            projectError = projectProblem
            if !detail.busy { dropHeldEventsOfFinishedRun(in: id) }
            opened = (id, detail.title, detail.isTeam)
            if currentSessionID != id || detail.isScheduledRun || readOnly == true {
                share([])
                filesAside = []
            }
            // Another conversation brings its own agent. Reading the same one again keeps a choice made in it.
            if currentSessionID != id, choices == agentChoices {
                chosenAgent = nil
                agentIsChosen = false
            }
            conversationAgentID = detail.agent
            currentSessionID = id
            chosenWork = nil
            currentRunID = nil
            pendingStop = nil
            readOnlyTranscript = detail.isScheduledRun || readOnly == true
            var loaded = detail.messages.map { m in
                ChatMessage(id: "m\(m.id)", role: m.role == "user" ? .user : .assistant, text: m.content,
                            steps: m.toolCalls.map { ChatStep(id: $0.id, name: $0.name, sentence: $0.summary,
                                                              status: $0.ok == false ? .failed : .done, durationMs: $0.durationMs, untrusted: $0.untrusted) },
                            finished: true, error: nil, sources: m.sources)
            }
            // The core kept the reply's steps but no run is finishing it (stopped, a restart, a quit mid-reply): say so,
            // so the conversation doesn't look done or stuck.
            if detail.interrupted && !detail.busy {
                if let last = loaded.indices.last, loaded[last].role == .assistant {
                    loaded[last].error = .cutOff
                } else {
                    loaded.append(ChatMessage(id: "cut-\(loaded.count)", role: .assistant, text: "", steps: [], finished: true, error: .cutOff))
                }
            }
            // The turn under way streams into a message of its own. A reply that already has steps goes on in that one.
            if detail.busy && (detail.isTeam || loaded.last?.role != .assistant) { loaded.append(ChatMessage(id: "\(detail.isTeam ? "team" : "a")-\(loaded.count)", role: .assistant, text: "", steps: [], finished: false, error: nil)) }
            messages = loaded
            forgetSubmissions()
            waiting = detail.waiting
            if let words = takenBack.removeValue(forKey: id) { putBack(words) }
            sentToTeam = []
            team = nil
            teamSpeaker = nil
            teamSnapshotThrough = 0
            isRunning = detail.busy
            joined = detail.busy && !detail.isTeam ? JoinedReply(base: loaded.last?.text ?? "") : nil
            isOutsideContent = detail.tainted
            isBorrowed = detail.borrowed
            outsideSource = nil
            composerError = nil
            openError = nil
            if detail.isTeam { await joinTeam() }
            guard opening == openings else { return }
            loadState = .loaded
        } catch {
            guard opening == openings else { return }
            loadState = .failed(describe(error))
            openError = "Heron couldn't open that conversation. \(describe(error))"
        }
    }

    /// The run is still blocked on its approval, so the approval moves to the Inbox rather than out of sight.
    private func leaveApproval() {
        guard var request = liveApproval else { return }
        request.sessionID = request.sessionID ?? currentSessionID
        liveApproval = nil
        onApprovalLeft?(request)
    }

    /// The transcript of an idle conversation already has the run that just ended. One that began since starts with `session`.
    private func dropHeldEventsOfFinishedRun(in id: String) {
        var begun = false
        heldEvents.removeAll { event in
            guard event.sessionID == id, !begun else { return false }
            switch event.kind {
            case .session, .messageTaken, .teamTurn: begun = true; return false
            case .runEnd: return false
            default: return true
            }
        }
    }

    /// What is typed in the box and the files with it stay there.
    public func startNewConversation() {
        leaveTextRequest()
        openings += 1
        if openingID != nil { loadState = .idle }
        openingID = nil
        joined = nil
        openError = nil
        leaveApproval()
        projectID = nil
        projectError = nil
        projectBindingKnown = true
        currentSessionID = nil
        conversationAgentID = nil
        // A chosen agent stays for the new conversation. Heron chosen by a button was for that one message.
        if chosenAgent == nil { agentIsChosen = false }
        chosenWork = nil
        currentRunID = nil
        pendingStop = nil
        messages = []
        forgetSubmissions()
        waiting = []
        team = nil
        teamSpeaker = nil
        teamSnapshotThrough = 0
        isRunning = false
        isOutsideContent = false
        isBorrowed = false
        outsideSource = nil
        readOnlyTranscript = false
        composerError = nil
        attachmentError = nil
    }

    // MARK: Attachments

    /// Reads `files` and puts them with the next message.
    public func attach(_ files: [URL]) async {
        await attach { [readAttachment] in
            var items: [SharedItem] = []
            for file in files.prefix(AttachmentReader.maxItems + 1) { items.append(try await readAttachment(file)) }
            return items
        }
    }

    /// Puts the picture or the files on the clipboard with the next message.
    public func attachClipboard() async {
        await attach { try await AttachmentReader.clipboard() }
    }

    private func attach(_ read: () async throws -> [SharedItem]) async {
        guard !readOnlyTranscript else { return }
        attachmentError = nil
        let batch = attachmentBatch
        readingAttachments += 1
        defer { if batch == attachmentBatch { readingAttachments -= 1 } }
        do {
            let items = try await read()
            guard batch == attachmentBatch else { return }
            guard attachments.count + items.count <= AttachmentReader.maxItems else {
                attachmentError = "Share at most \(AttachmentReader.maxItems) things at a time."
                return
            }
            attachments += items
        } catch {
            guard batch == attachmentBatch else { return }
            attachmentError = describe(error)
        }
    }

    /// Puts `items` with the next message, in place of what was there.
    func share(_ items: [SharedItem]) {
        attachmentBatch += 1
        readingAttachments = 0
        attachments = items
        attachmentError = nil
    }

    public func removeAttachment(_ id: UUID) {
        attachments.removeAll { $0.id == id }
        attachmentError = nil
    }

    /// Takes what was sent out of the box. Something added meanwhile stays.
    private func clear(_ sent: [SharedItem]) {
        attachments.removeAll { item in sent.contains { $0.id == item.id } }
    }

    /// What the core puts for the owner who shares something without a word.
    private static func said(_ words: String, _ shared: [SharedItem]) -> String {
        guard words.isEmpty, let first = shared.first else { return words }
        switch first.kind {
        case .picture: return "Look at this."
        case .recording: return "Listen to this."
        case .document: return "Read this."
        }
    }

    /// What a working team's stream repeats for such a message.
    private static func toTeam(_ words: String, _ shared: [SharedItem]) -> String {
        guard !shared.isEmpty else { return words }
        return said(words, shared) + "\n\n[Shared: " + shared.map(\.name).joined(separator: ", ") + "]"
    }

    /// The owner's words and what they shared, as the core shows them again later.
    private static func shown(_ words: String, _ shared: [SharedItem]) -> String {
        guard !shared.isEmpty else { return words }
        return said(words, shared) + "\n\n" + shared.map { "[Shared: \($0.name)]" }.joined(separator: "\n")
    }

    /// Leaves a scheduled transcript for a new conversation the owner can type in.
    public func continueInNewChat() {
        startNewConversation()
    }

    public func selectProject(_ id: Int?) async {
        guard !isChangingProject else { return }
        guard readyToSubmit, !isRunning, messages.isEmpty else {
            projectError = "Start a new conversation to change projects."
            return
        }
        let opening = openings
        let session = currentSessionID
        changingProject = opening
        defer { if changingProject == opening { changingProject = nil } }
        do {
            if let session {
                _ = try await client.intelligence(.bindProject(session, id))
                owedProjects[session] = nil
            }
            guard opening == openings else { return }
            projectID = id
            projectBindingKnown = true
            projectError = nil
        } catch {
            guard opening == openings else { return }
            projectError = describe(error)
            // The core may have it and only the answer was lost, so the next message asks first.
            if session != nil { projectBindingKnown = false }
        }
    }

    /// Before a message goes to a conversation whose project is not sure: asks which it has, and gives it the one it still has to get.
    private func settleProject(opening: Int) async throws {
        guard let session = currentSessionID, !projectBindingKnown || owedProjects[session] != nil else { return }
        var project = try await IntelligenceStore(client: client).conversationProject(session: session)
        if let owed = owedProjects[session] {
            if project != owed { _ = try await client.intelligence(.bindProject(session, owed)) }
            project = owed
            owedProjects[session] = nil
        }
        guard opening == openings else { return }
        projectID = project
        projectBindingKnown = true
        projectError = nil
    }

    /// Sends words typed on another page before the draft in the box.
    public func send(ahead words: String) async {
        draftAside = [composer, draftAside].filter { !$0.isEmpty }.joined(separator: "\n")
        composer = words
        filesAside = attachments + filesAside
        attachments = []
        await send()
    }

    /// Takes what was sent out of the box, unless it was changed meanwhile.
    private func takeOut(_ sent: String) {
        guard composer == sent else { return }
        (composer, draftAside) = (draftAside, "")
        attachments += filesAside
        filesAside = []
    }

    /// Sends the composer text (or `text` when given, as "Prep my day" does). While Heron replies, what is typed
    /// is added to that reply, at its next step or after it.
    public func send(_ text: String? = nil, title: String? = nil, when: WaitingMessage.When = .now) async {
        await submit(text.map { Submission(text: $0, title: title, agent: selectedAgentID, agentName: selectedAgent?.name, named: agentIsChosen) }, title: title, when: when)
    }

    /// Sends `prompt`, or what is in the box when there is none. A prompt leaves the box as it is.
    private func submit(_ prompt: Submission?, title: String? = nil, when: WaitingMessage.When = .now) async {
        guard readyToSubmit else { return }
        let opening = openings
        let draft = composer
        submitting = opening
        defer { if submitting == opening { submitting = nil } }
        let body = (prompt?.text ?? draft).trimmingCharacters(in: .whitespacesAndNewlines)
        if prompt == nil, addsToReply, !readOnlyTranscript, let id = currentSessionID {
            if !body.isEmpty { await add(body, to: id, when: when) }
            return
        }
        // What is in the box goes with what is typed there, not with a prompt the app sends.
        let shared = prompt?.shared ?? attachments
        guard !body.isEmpty || !shared.isEmpty, !readOnlyTranscript else { return }
        composerError = nil
        unsent = nil
        let agent = prompt?.agent ?? selectedAgentID
        let names = prompt?.named ?? agentIsChosen
        var sent = Submission(text: body, title: prompt?.title ?? title, shared: shared, agent: agent, agentName: prompt == nil ? selectedAgent?.name : prompt?.agentName)
        let hold = holdEvents()
        defer { release(hold) }
        do {
            if prompt == nil, currentSessionID == nil {
                let chosen = projectID
                let copy = try await startInCopy?(Self.said(body, shared))
                if let copy, let chosen { owedProjects[copy] = chosen }
                guard opening == openings else { return }
                if let copy { currentSessionID = copy }
            }
            try await settleProject(opening: opening)
            guard opening == openings else { return }
            guard projectBindingKnown else { throw CoreError.failed("Reload this conversation to check its project before sending.") }
            if currentSessionID == nil, let projectID {
                let id = try await IntelligenceStore(client: client).newConversation(project: projectID)
                guard opening == openings else { return }
                currentSessionID = id
            }
            if let chosenWork { try await begin(with: chosenWork, agent: agent) }
            guard opening == openings else { return }
            leaveTextRequest()
            // A conversation made just now, for a project or a copy, has no agent yet, so it is named.
            let named = names || (currentSessionID != nil && messages.isEmpty)
            let start = try await client.sendMessage(sessionID: currentSessionID, message: body, title: sent.title, agent: named ? agent : nil, attachments: shared)
            if prompt == nil {
                clear(shared)
                takeOut(draft)
            }
            var speaker = agent
            var speakerName = sent.agentName
            // "@Name" can pick someone the chip did not show.
            if !named, body.hasPrefix("@"), let told = (try? await client.session(id: start.sessionID))?.agent {
                speaker = told
                speakerName = knownAgents.first { $0.id == told }?.name
            }
            guard opening == openings else { return }
            if named || speaker != agent { conversationAgentID = speaker }
            sent.named = named || speaker != agent
            sent.agent = speaker
            sent.agentName = speakerName
            remember(agent: speaker, name: speakerName, ofRun: start.runID)
            currentSessionID = start.sessionID
            currentRunID = start.runID
            if hasTeamTranscript && isRunning { sentToTeam.append(Self.toTeam(body, shared)) }
            beginTurn(after: Self.shown(body, shared), sent: sent)
            isRunning = true
            release(hold)
            await loadSessions()
        } catch CoreError.sessionBusy {
            guard opening == openings else { return }
            composerError = ChatErrorCard.from(message: "", code: "session_busy", provider: nil, version: nil, agentName: replyAgentName)
            if prompt != nil { composerError?.text = "Try again when \(replyAgentName) finishes, or stop the current reply." }
        } catch CoreError.riskNoticeNotAccepted {
            guard opening == openings else { return }
            needsRiskNotice = true
        } catch CoreError.coreStopped {
            guard opening == openings else { return }
            coreWentAway()
            composerError = .coreStopped
            if prompt != nil { composerError?.text = "It stopped and didn't start again. Try again, or restart the core from the card at the top of the window." }
            unsent = prompt
        } catch {
            guard opening == openings else { return }
            composerError = ChatErrorCard(title: describe(error), text: prompt == nil ? "Your message is kept in the box." : "Your message didn't go out. What is in the box stays there.", actions: [.tryAgain])
            unsent = prompt
        }
    }

    // MARK: Messages sent while Heron replies

    private func add(_ words: String, to id: String, when: WaitingMessage.When) async {
        let opening = openings
        let draft = composer
        composerError = nil
        let hold = holdEvents()
        defer { release(hold) }
        do {
            let result = try await client.sendWhileBusy(sessionID: id, message: words, when: when)
            takeOut(draft)
            guard opening == openings else { return }
            switch result {
            case .waiting(let kept):
                if currentSessionID == id, !waiting.contains(where: { $0.id == kept.id }) { waiting.append(kept) }
            case .started(let start):
                // The reply was done before the message arrived.
                if currentSessionID == id {
                    currentRunID = start.runID
                    beginTurn(after: words)
                    isRunning = true
                }
            }
        } catch CoreError.riskNoticeNotAccepted {
            guard opening == openings else { return }
            needsRiskNotice = true
        } catch CoreError.coreStopped {
            guard opening == openings else { return }
            coreWentAway()
            composerError = .coreStopped
        } catch {
            guard opening == openings else { return }
            composerError = ChatErrorCard(title: describe(error), text: "Your message is kept in the box.", actions: [])
        }
    }

    /// Says when a waiting message is read. A held one is let go, and is sent at once when Heron is idle.
    public func release(_ message: WaitingMessage, when: WaitingMessage.When) async {
        await changeWaiting { try await $0.releaseWaiting(sessionID: $1, id: message.id, when: when) }
    }

    public func removeWaiting(_ message: WaitingMessage) async {
        await changeWaiting { _ = try await $0.removeWaiting(sessionID: $1, id: message.id) }
    }

    /// Takes a waiting message back into the box, after what is typed there.
    public func editWaiting(_ message: WaitingMessage) async {
        await changeWaiting { [weak self] client, id in
            let words = try await client.removeWaiting(sessionID: id, id: message.id)
            guard let self else { return }
            if self.currentSessionID == id {
                self.putBack(words)
            } else {
                self.takenBack[id] = [self.takenBack[id], words].compactMap { $0 }.joined(separator: "\n")
            }
        }
    }

    private func putBack(_ words: String) { composer = composer.isEmpty ? words : composer + "\n" + words }

    /// The core answers with a `waiting` event, which is what changes the list here.
    private func changeWaiting(_ change: @MainActor (any CoreClientProtocol, String) async throws -> Void) async {
        guard let id = currentSessionID else { return }
        do { try await change(client, id) } catch CoreError.notFound {
            // Heron read it a moment ago. The transcript shows it.
        } catch {
            guard currentSessionID == id else { return }
            composerError = ChatErrorCard(title: describe(error), text: "The waiting message is as it was.", actions: [])
        }
    }

    /// Face and voice scores for a Talk phrase, once the owner is enrolled (U10).
    @ObservationIgnored public var spokenEvidence: (@MainActor (SpokenUtterance) async -> UtteranceEvidence?)?

    /// Sends one spoken turn to the utterance route. The core decides whose words they are and where they go.
    /// Words that are not provably the owner's run in a Talk session of their own, and the open conversation does
    /// not change. Only a turn the core puts in the open conversation (the owner's verified words, or Talk heard
    /// again while a Talk session is open) shows here, as `send` shows a typed message. The open conversation's
    /// events are held meanwhile, as in `send`, so a fast reply cannot land before its messages exist.

    public func sendSpoken(_ phrase: SpokenUtterance) async throws -> UtteranceOutcome {
        var utterance = phrase
        if let spokenEvidence { utterance.evidence = await spokenEvidence(phrase) }
        let shared = attachments
        utterance.attachments = shared
        // A Talk session is not the owner's conversation, so it is never named as the one a verified turn joins.
        let owners = sessions.first { $0.id == currentSessionID }?.isHeardAtTheDesk == true ? nil : currentSessionID
        let hold = holdEvents()
        let agent = selectedAgentID
        let outcome: UtteranceOutcome
        do {
            outcome = try await client.sendUtterance(utterance, sessionID: owners, agent: conversationAgentIsGone ? nil : agent)
        } catch {
            release(hold)
            throw error
        }
        switch outcome {
        case .started(let verdict, let runID):
            remember(agent: verdict.agentID ?? agent, name: agent == verdict.agentID ?? agent ? selectedAgent?.name : nil, ofRun: runID)
            clear(shared)
        case .draft(let words):
            // What was typed stays, and the spoken words go after it.
            composer = composer.isEmpty ? words : composer + " " + words
        case .dropped, .stop:
            break
        }
        if case .started(let verdict, let runID) = outcome, verdict.sessionID == currentSessionID {
            currentRunID = runID
            beginTurn(after: Self.shown(utterance.text, shared), sent: Submission(text: utterance.text, shared: shared, agent: verdict.agentID ?? agent))
            isRunning = true
        }
        release(hold)
        await loadSessions()
        return outcome
    }

    /// The owner's words, then an empty reply for what comes next.
    private func beginTurn(after words: String, sent: Submission? = nil) {
        joined?.needsReload = true
        mutateAssistant { $0.finished = true }
        submissions["u-\(messages.count)"] = sent
        messages.append(ChatMessage(id: "u-\(messages.count)", role: .user, text: words, steps: [], finished: true, error: nil))
        messages.append(ChatMessage(id: "a-\(messages.count)", role: .assistant, text: "", steps: [], finished: false, error: nil))
    }

    /// Reads the open team chat, with what the turn under way has said so far. `open` holds its events meanwhile,
    /// and those that text already covers are dropped.
    private func joinTeam() async {
        guard await loadTeam(), isRunning, let text = team?.turnText, let seq = team?.seq else { return }
        mutateAssistant { if !$0.finished { $0.text = text } }
        teamSnapshotThrough = seq
    }

    private func refreshTeam() {
        let opening = openings
        Task {
            guard opening == openings else { return }
            await loadTeam()
        }
    }

    /// Reads the open team chat's bots and tasks.
    @discardableResult
    private func loadTeam() async -> Bool {
        guard hasTeamTranscript, let id = currentSessionID else { return false }
        let opening = openings
        let request = UUID()
        teamRead = request
        guard var loaded = try? await client.team(id: id), loaded.id == id,
              opening == openings, id == currentSessionID, teamRead == request else { return false }
        if !isRunning {
            loaded.busy = false
            loaded.turn = nil
        }
        team = loaded
        if let teamSpeaker { showTeamTurn(teamSpeaker) }
        return true
    }

    private func showTeamTurn(_ bot: String) {
        teamSpeaker = bot
        team?.busy = true
        team?.status = "working"
        let turn = team?.members.firstIndex { $0.name == bot }
        team?.turn = turn
    }

    /// The agent `runID` was started with from this app. Nil for a run started elsewhere.
    public func agent(ofRun runID: String) -> String? {
        runAgents.last { $0.runID == runID }?.agent
    }

    /// The agent whose voice reads the reply of `runID`.
    /// Gives the conversation its choice before its first message, so it holds from the first word.
    private func begin(with work: WorkChoice, agent: String) async throws {
        let opening = openings
        let prior = currentSessionID
        let made = try await prior == nil ? IntelligenceStore(client: client).newConversation(project: nil) : nil
        guard opening == openings, let id = prior ?? made else { return }
        do { _ = try await client.work(.setSession(id, work, agent: agent)) } catch {
            // The message was not sent, so no empty conversation stays behind.
            if let made { try? await client.deleteSession(id: made) }
            throw error
        }
        guard opening == openings else { return }
        currentSessionID = id
        chosenWork = nil
    }

    func remember(agent: String, name: String? = nil, ofRun runID: String) {
        runAgents.append((runID: runID, agent: agent, name: name ?? (agent == selectedAgentID ? selectedAgentName : nil)))
        if runAgents.count > 32 { runAgents.removeFirst(runAgents.count - 32) }
    }

    private func holdEvents() -> Int {
        lastHold += 1
        holds.insert(lastHold)
        return lastHold
    }

    /// Ends one wait. After the last one, what arrived meanwhile is handled in order. A second call for the same wait does nothing.
    private func release(_ hold: Int) {
        guard holds.remove(hold) != nil, holds.isEmpty else { return }
        let held = heldEvents
        heldEvents = []
        for event in held {
            if accepts(event) { handle(event) } else if case .approval = event.kind { onOtherApproval?(event) }
        }
    }

    /// Puts back a live approval for the open conversation after a resync: the original event is not replayed.
    public func restore(liveApproval request: ApprovalRequest) {
        guard request.sessionID == currentSessionID, currentSessionID != nil else { return }
        liveApproval = request
        isRunning = true
        if request.tainted { isOutsideContent = true; outsideSource = request.outsideSource ?? outsideSource }
    }

    public func clearRiskNoticeRequest() { needsRiskNotice = false }

    /// A spoken turn needs the risk notice accepted first, as a typed one does.
    public func requestRiskNotice() { needsRiskNotice = true }

    /// "Try again" on the composer's card: sends the message that did not go out, which is in the box unless the app sent it.
    public func retry() async {
        await submit(unsent)
    }

    /// "Try again" under a reply that failed: sends the message it answered, with its files and to the same agent. What is
    /// in the box stays there.
    public func retry(under id: ChatMessage.ID) async {
        guard readyToSubmit, !isRunning, liveApproval == nil, let reply = messages.firstIndex(where: { $0.id == id }),
              let asked = messages[..<reply].last(where: { $0.role == .user }) else { return }
        if let sent = submissions[asked.id] { return await submit(sent) }
        // The transcript has the words and the names of the files, but not the files.
        guard let words = Self.wordsWithoutFiles(asked.text) else {
            return await submit(Submission(text: asked.text, agent: selectedAgentID, agentName: selectedAgent?.name, named: agentIsChosen))
        }
        let isFree = composer.isEmpty && attachments.isEmpty
        if isFree { composer = words }
        composerError = ChatErrorCard(title: "The files that went with that message aren't here any more",
                                      text: isFree ? "The words are in the box. Add the files again, then send it." : "Send or clear your draft first, then try again and add the files.", actions: [])
        unsent = nil
    }

    /// The words of a message that went with files, as `shown` puts them. Nil when it had none.
    private static func wordsWithoutFiles(_ shown: String) -> String? {
        guard let gap = shown.range(of: "\n\n[Shared: ", options: .backwards),
              shown[gap.lowerBound...].dropFirst(2).split(separator: "\n").allSatisfy({ $0.hasPrefix("[Shared: ") && $0.hasSuffix("]") }) else { return nil }
        return String(shown[..<gap.lowerBound])
    }

    private func forgetSubmissions() {
        submissions = [:]
        unsent = nil
    }

    /// The last message got its answer, so nothing sends it again.
    private func settleSubmission() {
        if let last = messages.last(where: { $0.role == .user }) { submissions[last.id] = nil }
    }

    /// The Stop button and Esc. The core ends the run and sends `cancelled` and `run_end`. When it answers that
    /// nothing is running here (the run ended, or a restarted core never had it), the reply is over: the
    /// composer is freed rather than left on a Stop button that does nothing.
    public func stop() async {
        guard let id = currentSessionID, !isStopping, isRunning || composerError?.actions == [.stopReply] else { return }
        let request = UUID()
        pendingStop = request
        do {
            // nothing is left to stop
            let cancelled = try await client.cancel(sessionID: id)
            guard pendingStop == request else { return }
            clearStop()
            if !cancelled { endRun() }
        } catch {
            guard pendingStop == request else { return }
            clearStop()
            if case CoreError.coreStopped = error { coreWentAway(); return }
            composerError = ChatErrorCard(title: "\(replyAgentName) couldn't stop the reply", text: describe(error), actions: [.stopReply])
        }
    }

    private func clearStop() {
        pendingStop = nil
        if composerError?.actions == [.stopReply] { composerError = nil }
    }

    /// The core restarted or stopped: a reply it was running is gone and sends nothing more. Without this the
    /// conversation stays "running" (Stop instead of Send, the box disabled under a dead approval) until a
    /// resync that a stopped core never sends.
    public func coreWentAway() {
        guard isRunning || liveApproval != nil else { return }
        mutateAssistant { m in if !m.finished { m.error = .cutOff } }
        for i in waiting.indices { waiting[i].held = true }
        endRun()
    }

    /// The reply is over: the composer is free and the reply shows as finished.
    private func endRun() {
        clearStop()
        isRunning = false
        teamSpeaker = nil
        team?.busy = false
        team?.turn = nil
        liveApproval = nil
        mutateAssistant { $0.finished = true }
    }

    /// Answers the open sheet. `scope` is once, session or always; `deny` refuses.
    public func answer(_ decision: ApprovalDecision) async {
        guard let request = liveApproval else { return }
        let recipient = hasTeamTranscript ? "The team" : replyAgentName
        answerProblem = nil
        locallyAnswered.insert(request.id)
        do {
            try await client.approve(id: request.id, decision: decision)
            if liveApproval?.id == request.id { liveApproval = nil }
        } catch CoreError.notFound {
            locallyAnswered.remove(request.id)
            guard liveApproval?.id == request.id else { return }
            liveApproval = nil
            composerError = ChatErrorCard(title: "\(recipient) is no longer waiting for that answer",
                                          text: "It was answered somewhere else, or it waited too long.", actions: [])
        } catch {
            locallyAnswered.remove(request.id)
            if liveApproval?.id == request.id { answerProblem = "\(recipient) didn't get your answer. \(describe(error))" }
        }
    }

    public func clearAnsweredElsewhere() { answeredElsewhere = false }

    /// True when `event` belongs to the open conversation.
    public func accepts(_ event: CoreEvent) -> Bool {
        if let sid = event.sessionID, sid == currentSessionID { return true }
        return false
    }

    /// True while a send waits for the core's answer, or a conversation is being read: conversation events are held until it comes.
    public var isHoldingEvents: Bool { !holds.isEmpty }

    public func handle(_ event: CoreEvent) {
        if isHoldingEvents, event.sessionID != nil { heldEvents.append(event); return }
        guard accepts(event) else {
            // A spoken turn runs in a conversation of its own. When it ends, the sidebar learns its title and count.
            if case .runEnd = event.kind, let sid = event.sessionID, sessions.first(where: { $0.id == sid })?.isHeardAtTheDesk != false {
                Task { await loadSessions() }
            }
            return
        }
        if event.isRunEnding, let run = event.runID, let current = currentRunID, run != current { return }
        let inTeamSnapshot = event.seq > 0 && event.seq <= teamSnapshotThrough
        switch event.kind {
        case .session(_, let runID):
            currentRunID = runID
            isRunning = true
        case .text(let chunk):
            if inTeamSnapshot { break }
            mutateAssistant { $0.text += chunk }
        case .toolStart(let id, let name, let summary, _):
            stepStarts[id] = now()
            var isNew = true
            mutateAssistant { m in
                // The transcript may have the step already, when its conversation was opened as the step began.
                if let i = m.steps.firstIndex(where: { $0.id == id }) { m.steps[i].status = .running; isNew = false; return }
                m.text = FileMarks.removed(from: m.text)
                m.settledCharacters = m.text.count
                m.steps.append(ChatStep(id: id, name: name, sentence: summary, status: .running, durationMs: nil, untrusted: false))
            }
            if isNew { joined?.needsReload = true }
        case .toolEnd(let id, _, let ok, let preview):
            let started = stepStarts.removeValue(forKey: id)
            let ms = started.map { Int(now().timeIntervalSince($0) * 1000) }
            mutateAssistant { m in
                guard let i = m.steps.firstIndex(where: { $0.id == id }) else { return }
                m.steps[i].status = ok ? .done : .failed
                m.steps[i].durationMs = ms
                if !preview.isEmpty && ok { m.steps[i].sentence = m.steps[i].sentence.hasSuffix("…") ? preview : m.steps[i].sentence }
            }
        case .approval(let request):
            liveApproval = request
            if request.tainted { isOutsideContent = true; outsideSource = request.outsideSource ?? outsideSource }
            mutateAssistant { m in
                if let i = m.steps.lastIndex(where: { $0.status == .running }) {
                    m.steps[i].status = .waiting
                    m.steps[i].sentence = "Waiting for you: \(request.summary)"
                } else {
                    // The approval came before its tool_start: show the wait as its own step.
                    m.steps.append(ChatStep(id: Self.approvalStepPrefix + request.id, name: request.tool,
                                            sentence: "Waiting for you: \(request.summary)", status: .waiting, durationMs: nil, untrusted: false))
                }
            }
        case .approvalResolved(let id, let decision):
            if liveApproval?.id == id {
                liveApproval = nil
                // The core also takes a request back itself, when its reply ends.
                if decision != "cancelled", !locallyAnswered.contains(id) { answeredElsewhere = true }
            }
            locallyAnswered.remove(id)
            mutateAssistant { m in
                guard let i = m.steps.lastIndex(where: { $0.status == .waiting }) else { return }
                // A step made for the approval gives way to the real tool_start; a tool's own step carries on.
                if m.steps[i].id.hasPrefix(Self.approvalStepPrefix) { m.steps.remove(at: i) } else { m.steps[i].status = .running }
            }
        case .approvalParked(let id, _):
            if liveApproval?.id == id { liveApproval = nil }
            mutateAssistant { m in
                if let i = m.steps.lastIndex(where: { $0.status == .waiting }) {
                    m.steps[i].status = .movedToInbox
                    m.steps[i].sentence = "Moved to your Inbox"
                }
            }
        // `done`, `error` and `cancelled` come once the core has freed the conversation: it takes the next
        // message from here, even while it still learns from this exchange before `run_end`.
        case .done(let text, _, let sources):
            settleSubmission()
            if let reply = joined, !reply.needsReload {
                // Its numbers go on from those of the part before it, and its sources are the whole reply's.
                mutateAssistant { $0.text = reply.base + text; if !sources.isEmpty { $0.sources = sources } }
                joined = nil
            } else {
                mutateAssistant { m in
                    if m.text.isEmpty {
                        m.text = text
                    } else if !sources.isEmpty {
                        m.text = String(m.text.prefix(m.settledCharacters)) + text
                    }
                    m.sources = sources
                }
            }
            endRun()
        case .cancelled:
            settleSubmission()
            mutateAssistant { $0.text = FileMarks.removed(from: $0.text, live: true) }
            joined = nil
            endRun()
        case .error(let message, let code, let provider, let version, let login, let hint):
            let card = ChatErrorCard.from(message: message, code: code, provider: provider, version: version, login: login, hint: hint, agentName: replyAgentName)
            mutateAssistant { $0.text = FileMarks.removed(from: $0.text, live: true); $0.error = card }
            joined = nil
            endRun()
            if code == "risk_notice_not_accepted" { needsRiskNotice = true }
        case .runEnd:
            endRun()
            Task { await loadSessions() }
            if hasTeamTranscript { refreshTeam() }
            if joined != nil { Task { await reloadJoinedReply() } }
        case .waiting(let list):
            waiting = list
        case .messageTaken(let id, let text):
            waiting.removeAll { $0.id == id }
            currentRunID = event.runID ?? currentRunID
            // Nothing was said since the last message, so no empty reply stays between the two.
            if let last = messages.last, last.role == .assistant, last.text.isEmpty, last.steps.isEmpty, last.error == nil { messages.removeLast() }
            beginTurn(after: text)
            isRunning = true
        case .teamTurn(let bot):
            if inTeamSnapshot {
                currentRunID = currentRunID ?? event.runID
                break
            }
            if let id = event.sessionID, !hasTeamTranscript { opened = (id, title, true) }
            currentRunID = event.runID ?? currentRunID
            joined = nil
            isRunning = true
            showTeamTurn(bot)
            // A reply that is still empty is this bot's.
            if let last = messages.last, last.role == .assistant, !last.finished, last.text.isEmpty, last.steps.isEmpty { break }
            mutateAssistant { $0.finished = true }
            messages.append(ChatMessage(id: "team-\(messages.count)", role: .assistant, text: "", steps: [], finished: false, error: nil))
        case .teamMessage(let words):
            if let sent = sentToTeam.firstIndex(of: words) { sentToTeam.remove(at: sent) } else { beginTurn(after: words) }
        case .teamTasks:
            // The core posts tasks after the member's turn and before any separate notice.
            if hasTeamTranscript { mutateAssistant { $0.teamPostLength = $0.text.count } }
            refreshTeam()
        case .allowed(let text, _):
            mutateAssistant { if !$0.notes.contains(text) { $0.notes.append(text) } }
        case .usage, .model, .notice, .notification, .presence, .speak, .ringAsk, .ring, .ringEnd, .lookRequest, .agentVoice, .teamSaid, .learned, .verdict, .resync, .feedbackTick, .contextPressure, .sessionHandoff, .artifactChanged, .officeChanged, .focusChanged, .memoryChanged, .visitChanged, .unrestrictedChanged, .browserWaiting:
            break
        }
    }

    /// A reply joined midway, in more than one step: its whole transcript is read once it is over.
    private func reloadJoinedReply() async {
        guard joined != nil, !isRunning, openingID == nil, let id = currentSessionID else { return }
        joined = nil
        await open(id: id, readOnly: readOnlyTranscript)
    }

    private func mutateAssistant(_ body: (inout ChatMessage) -> Void) {
        guard let i = messages.lastIndex(where: { $0.role == .assistant }) else { return }
        body(&messages[i])
    }
}

// MARK: Approvals (the feed outside the chat thread)

@MainActor
@Observable
public final class ApprovalsStore {
    public let client: any CoreClientProtocol
    /// Live approvals for conversations other than the open one.
    public private(set) var live: [ApprovalRequest] = []
    /// Parked approvals from schedules and phone turns.
    public private(set) var parked: [ParkedApproval] = [] {
        didSet {
            let left = Set(parked.map(\.id))
            for item in oldValue where !left.contains(item.id) { onParkedEnded?(item.id) }
        }
    }
    /// A parked step was allowed or dismissed, here or elsewhere.
    @ObservationIgnored var onParkedEnded: ((Int) -> Void)?
    public private(set) var loadState: LoadState = .idle
    /// Why the last answer did not go through, shown at the top of the Inbox until the next one.
    public private(set) var error: String?
    /// The last "Always allow" answer went through, and wasn't kept. Shown until the next one.
    public private(set) var notice: String?

    public init(client: any CoreClientProtocol) { self.client = client }

    /// What the sidebar's gold count and the menu bar's dot show.
    public var waitingCount: Int { live.count + parked.count }

    public func load() async {
        loadState = .loading
        do { parked = try await client.approvals(); loadState = .loaded } catch { loadState = .after(error) }
    }

    public func add(_ request: ApprovalRequest) {
        if !live.contains(where: { $0.id == request.id }) { live.append(request) }
    }

    /// After a resync: the live list becomes exactly what the core is waiting on now.
    public func replaceLive(with requests: [ApprovalRequest]) { live = requests }

    public func handle(_ event: CoreEvent) {
        switch event.kind {
        case .approvalResolved(let id, _): live.removeAll { $0.id == id }
        case .approvalParked(let id, _):
            live.removeAll { $0.id == id }
            Task { await load() }
        case .allowed(let text, kept: false): notice = text
        default: break
        }
    }

    public func clearError() { (error, notice) = (nil, nil) }

    public func answer(_ request: ApprovalRequest, _ decision: ApprovalDecision) async {
        clearError()
        do {
            try await client.approve(id: request.id, decision: decision)
            live.removeAll { $0.id == request.id }
        } catch CoreError.notFound {
            live.removeAll { $0.id == request.id }
            error = "This request was answered somewhere else or has expired."
        } catch { self.error = "Couldn't send your answer. \(describe(error))" }
    }

    /// Approving a parked item runs this one step now; dismissing drops it.
    public func answerParked(_ item: ParkedApproval, _ action: ParkedAction) async {
        clearError()
        do {
            notice = try await client.answerParked(id: item.id, card: item.card, action: action)
            parked.removeAll { $0.id == item.id }
        } catch {
            self.error = describe(error)
            // It may wait again with a new card.
            if let now = try? await client.approvals() { parked = now }
        }
    }
}
