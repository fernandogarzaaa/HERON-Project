import Foundation
import Observation
import HeronCore

/// One of the first jobs the guide offers. Each ends in a small file, so the owner sees Heron use a tool, ask first,
/// and leave something behind.
public struct FirstJobIdea: Identifiable, Equatable, Sendable {
    public var id: String
    public var symbol: String
    public var title: String
    public var about: String
    /// What the guide asks before the job starts, and an example of an answer.
    public var question: String
    public var example: String
    /// The answer is a folder picked in a panel, not words.
    public var picksFolder = false

    public static let week = FirstJobIdea(id: "week", symbol: "calendar", title: "Plan my week", about: "Tell me what is on, and get a plan",
                                          question: "What is on this week?", example: "Dentist on Tuesday, a report due Friday")
    public static let folder = FirstJobIdea(id: "folder", symbol: "folder", title: "Make sense of a folder", about: "I look at the file names, and move nothing",
                                            question: "Which folder?", example: "", picksFolder: true)
    public static let draft = FirstJobIdea(id: "draft", symbol: "pencil.line", title: "Write a first draft", about: "An email, a letter or a post",
                                           question: "What should it say, and to whom?", example: "Ask my landlord to fix the heating")
    public static let offered = [week, folder, draft]

    /// The owner's own words are the whole job.
    static func own(_ words: String) -> FirstJobIdea {
        FirstJobIdea(id: "own", symbol: "text.bubble", title: words.count > 40 ? String(words.prefix(40)) + "…" : words, about: "", question: "What should I do?", example: "")
    }

    /// What Heron is asked. The file is named so that the owner can find it, and nothing they have is touched.
    func prompt(_ answer: String) -> String {
        switch id {
        case "week":
            "Plan my week. This is what is on: \(answer)\nSpread it over the days, with room to breathe. " + Self.saving("my-week.md") + " Then tell me in one or two sentences what you planned."
        case "folder":
            "Look at the names of the files in this folder: \(answer)\nTell me what is in it: the main groups, what looks like a copy, and what I could probably throw away. Don't open, move, rename or delete anything in it. "
                + Self.saving("folder-notes.md") + " Then tell me in one or two sentences what you found."
        case "draft":
            "Write a first draft of this: \(answer)\nKeep it short and natural. Don't send it. " + Self.saving("first-draft.md") + " Then tell me in one or two sentences what you wrote."
        default:
            answer + "\n\nIf this gives me something to keep, save it. " + Self.saving("first-job.md") + " Then tell me in one or two sentences what you did."
        }
    }

    private static func saving(_ name: String) -> String {
        "Save it with your file tool as \(name) in the working folder. If that name is taken, choose a new one. Change no other file."
    }
}

/// The guide's first job. It runs as an ordinary conversation in `chat`, so it is there afterwards like any other;
/// this only follows how far it is.
@MainActor
@Observable
public final class FirstJobStore {
    public enum Phase: Equatable, Sendable {
        /// Picking a job.
        case choosing
        /// Answering the one question about it.
        case telling
        case working
        /// It ended well and left a file: the first catch.
        case caught
        /// It ended well with words only.
        case answered
        /// The owner said no, and nothing was saved.
        case refused
        /// The question was not answered in time and waits in the Inbox.
        case parked
        case failed(ChatErrorCard)
    }

    public let chat: ChatStore
    private let client: any CoreClientProtocol
    public private(set) var idea: FirstJobIdea?
    /// What the owner typed about the job, or their own job before one is picked. Kept when a job fails, so nothing is typed twice.
    public var words = ""
    public var folder: URL?
    /// What the job made or changed, from the core's own record of the run.
    public private(set) var files: [RunFileDiff] = []
    private enum Progress: Equatable { case before, starting, running, over(Phase) }
    private var progress = Progress.before
    private var saidNo = false
    private var stopped = false

    public init(client: any CoreClientProtocol, chat: ChatStore) {
        self.client = client
        self.chat = chat
    }

    public var phase: Phase {
        switch progress {
        case .before: idea == nil ? .choosing : .telling
        case .starting, .running: .working
        case .over(let phase): phase
        }
    }

    /// The run is over and its result has not been read yet. The view calls `settle` when this turns true.
    public var needsSettling: Bool { progress == .running && !chat.isRunning }

    public var steps: [ChatStep] { reply?.steps ?? [] }
    public var answerText: String { reply?.text ?? "" }
    private var reply: ChatMessage? { chat.messages.last { $0.role == .assistant } }

    private var answer: String {
        if idea?.picksFolder == true { return folder?.path ?? "" }
        return words.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    public var canStart: Bool { !answer.isEmpty && (progress == .before || !chat.isRunning) }

    public func pick(_ new: FirstJobIdea) {
        if new.id != idea?.id { words = "" }
        idea = new
        progress = .before
    }

    /// Back to the list of jobs.
    public func chooseAgain() {
        idea = nil
        words = ""
        folder = nil
        progress = .before
    }

    /// Back to the question, with the answer still there.
    public func changeWords() { progress = .before }

    public func startOwn() async {
        guard canStart else { return }
        idea = .own(answer)
        await start()
    }

    public func start() async {
        guard let idea, canStart else { return }
        let prompt = idea.prompt(answer)
        files = []
        saidNo = false
        stopped = false
        progress = .starting
        // A conversation of its own, with Heron, also when setup is run again from another one.
        chat.startNewConversation()
        chat.keepSelection(among: [])
        await chat.send(prompt, title: idea.title)
        if let problem = chat.composerError {
            progress = .over(.failed(problem))
        } else if chat.needsRiskNotice {
            progress = .before
        } else {
            progress = .running
        }
    }

    public func answer(_ decision: ApprovalDecision) async {
        if decision == .deny { saidNo = true }
        await chat.answer(decision)
    }

    public func stop() async {
        stopped = true
        await chat.stop()
    }

    /// Reads how the job ended. Only a file the core recorded for this run counts as a catch, never the reply's own words.
    public func settle() async {
        guard needsSettling else { return }
        if stopped {
            progress = .before
            return
        }
        if let error = reply?.error {
            progress = .over(.failed(error))
            return
        }
        if let run = chat.currentRunID, let changed = try? await client.runDiff(id: run) {
            files = changed.filter { $0.status == "created" || $0.status == "changed" }
        }
        // Another job may have begun while the core answered.
        guard needsSettling else { return }
        let wrote = steps.contains { $0.status == .done && ["write_file", "edit_file"].contains($0.name) }
        if !files.isEmpty || wrote {
            progress = .over(.caught)
        } else if steps.contains(where: { $0.status == .movedToInbox }) {
            progress = .over(.parked)
        } else {
            progress = .over(saidNo ? .refused : .answered)
        }
    }

    public func reset() {
        chooseAgain()
        files = []
        saidNo = false
        stopped = false
    }
}
