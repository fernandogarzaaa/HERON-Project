import Foundation

// Show Heron once: the owner does a task, and Heron learns to repeat it (docs/features/show-once.md, `src/show.rs`).

/// One thing the owner did while showing a task.
public struct ShownAction: Sendable, Equatable {
    public enum Did: String, Sendable {
        case click, menu, drag, type, key
        /// Something was typed that is not kept.
        case secret = "private"
        /// Something was done in a window Heron leaves out.
        case hidden
    }

    public var did: Did
    public var app = ""
    public var bundle = ""
    public var window = ""
    public var target = ""
    public var value = ""

    var json: IntelligenceJSON {
        .object(["did": .string(did.rawValue), "app": .string(app), "bundle": .string(bundle), "window": .string(window),
                 "target": .string(target), "value": .string(value)])
    }
}

/// Where a click or a key landed.
public struct ShownSpot: Sendable, Equatable {
    public var window: FrontWindow
    /// The name of the button, field or item. Empty when it has none.
    public var name: String
    /// A password field, or one that can't be told not to be one.
    public var isSecret: Bool

    public init(window: FrontWindow, name: String = "", isSecret: Bool = false) {
        self.window = window
        self.name = name
        self.isSecret = isSecret
    }
}

/// What a showing is worth keeping of what was seen and heard. It is held in memory only, and the core cleans it again.
public struct ShowTape: Sendable {
    static let maxActions = 900
    static let maxTyped = 1_000

    /// What the pill says.
    public enum Status: Sendable, Equatable { case recording, password, leftOut }

    public private(set) var actions: [ShownAction] = []
    public private(set) var status: Status = .recording
    private let exclude: [String]

    public init(exclude: [String] = []) { self.exclude = exclude }

    /// Longer than one task: the showing stops here.
    public var isFull: Bool { actions.count >= Self.maxActions }

    /// Whether nothing may be read from this window. Without a title, a private browser window can't be told from another.
    public static func leavesOut(_ window: FrontWindow, exclude: [String]) -> Bool {
        let bundle = window.bundle.lowercased()
        let browsers = ["safari", "chrome", "chromium", "firefox", "edgemac", "brave", "thebrowser", "opera", "vivaldi", "duckduckgo", "orion"]
        return WatchExclusions.excludes(window, extra: exclude)
            || (window.title.trimmingCharacters(in: .whitespaces).isEmpty && browsers.contains { bundle.contains($0) })
    }

    public mutating func click(_ spot: ShownSpot, menu: Bool = false) { add(menu ? .menu : .click, spot) }

    public mutating func drag(_ from: ShownSpot, to: ShownSpot) {
        // Where it was dropped may be a window that is left out.
        add(.drag, from, value: Self.leavesOut(to.window, exclude: exclude) ? "" : to.name)
    }

    /// A shortcut, or Return.
    public mutating func key(_ name: String, in spot: ShownSpot) {
        if spot.isSecret { hush(spot) } else { add(.key, spot, value: name) }
    }

    public mutating func type(_ text: String, in spot: ShownSpot) {
        guard !spot.isSecret else { return hush(spot) }
        if let last = typing(in: spot) {
            if actions[last].value.count < Self.maxTyped { actions[last].value += text }
            status = .recording
        } else {
            add(.type, spot, value: text)
        }
    }

    public mutating func backspace(in spot: ShownSpot) {
        guard !spot.isSecret else { return hush(spot) }
        guard let last = typing(in: spot) else { return }
        actions[last].value = String(actions[last].value.dropLast())
        if actions[last].value.isEmpty { actions.removeLast() }
    }

    /// Something private is being typed: only that much is kept, once.
    public mutating func hush(_ spot: ShownSpot) {
        guard !Self.leavesOut(spot.window, exclude: exclude) else { return hide() }
        status = .password
        let line = ShownAction(did: .secret, app: spot.window.app, bundle: spot.window.bundle, window: spot.window.title)
        if actions.last != line { append(line) }
    }

    /// What the pill shows while nothing is happening.
    public mutating func look(at window: FrontWindow?) {
        status = window.map { Self.leavesOut($0, exclude: exclude) } == true ? .leftOut : .recording
    }

    private mutating func hide() {
        status = .leftOut
        let line = ShownAction(did: .hidden)
        if actions.last != line { append(line) }
    }

    private func typing(in spot: ShownSpot) -> Int? {
        guard let last = actions.last, last.did == .type, last.bundle == spot.window.bundle, last.window == spot.window.title,
              last.target == spot.name, !Self.leavesOut(spot.window, exclude: exclude) else { return nil }
        return actions.count - 1
    }

    private mutating func add(_ did: ShownAction.Did, _ spot: ShownSpot, value: String = "") {
        guard !Self.leavesOut(spot.window, exclude: exclude) else { return hide() }
        status = .recording
        append(ShownAction(did: did, app: spot.window.app, bundle: spot.window.bundle, window: spot.window.title, target: spot.name, value: value))
    }

    private mutating func append(_ action: ShownAction) { if !isFull { actions.append(action) } }
}

/// What hears the mouse and the keyboard during a showing. The app target has the real one, so no test can listen.
public protocol ShowProbe: Sendable {
    /// Accessibility: the names of windows, buttons and fields.
    var canSee: Bool { get }
    /// Input Monitoring: clicks and keys.
    var canHear: Bool { get }
    /// Shows macOS's own prompts for what is missing.
    func requestAccess()
    /// Starts a new tape. False when macOS doesn't allow it.
    func start(exclude: [String]) -> Bool
    /// While paused nothing is heard.
    func pause(_ on: Bool)
    /// What the pill says now, and whether the tape is full.
    func status() -> (ShowTape.Status, isFull: Bool)
    /// Stops listening and hands over the tape, which is then empty.
    func stop() -> [ShownAction]
}

// MARK: The core's side

/// The routes under `/api/show`.
public enum ShowRequest: Sendable, Equatable {
    case state
    case record(name: String, actions: [ShownAction])
    case discard
    /// Deletes every other line, and has the model write the steps from these.
    case steps(keep: [Int])
    case practise(ShownPlan)
    case save
    case run(skill: String, values: [String: String])
    case forget(skill: String)

    var wire: (method: String, path: String, body: IntelligenceJSON?) {
        switch self {
        case .state: return ("GET", "/show", nil)
        case let .record(name, actions): return ("POST", "/show", .object(["name": .string(name), "actions": .array(actions.map(\.json))]))
        case .discard: return ("DELETE", "/show", nil)
        case let .steps(keep): return ("POST", "/show/steps", .object(["keep": .array(keep.map { .number(Double($0)) })]))
        case let .practise(plan): return ("POST", "/show/practice", plan.json)
        case .save: return ("POST", "/show/save", .object([:]))
        case let .run(skill, values): return ("POST", "/show/learned/\(skill)/run", .object(["values": .object(values.mapValues { .string($0) })]))
        case let .forget(skill): return ("DELETE", "/show/learned/\(skill)", nil)
        }
    }
}

/// The recording being checked, and the tasks Heron has learned.
public struct ShowState: Sendable, Equatable, Decodable {
    public var recording: ShownRecording?
    public var learned: [LearnedTask]
    public var maxMinutes: Int
}

public struct ShownRecording: Sendable, Equatable, Decodable {
    public enum Practice: String, Sendable, Decodable { case none, running, done }

    public var id: String
    public var name: String
    /// When it is deleted if it isn't saved.
    public var until: Int
    public var lines: [ShownLine]
    public var plan: ShownPlan?
    public var practice: Practice
    public var practiceSession: String?
}

/// One line of "Here's what I saw".
public struct ShownLine: Sendable, Equatable, Decodable, Identifiable {
    public var n: Int
    public var app: String
    public var window: String
    public var text: String
    /// Heron did not see this part.
    public var isPrivate: Bool
    public var id: Int { n }

    private enum CodingKeys: String, CodingKey { case n, app, window, text, isPrivate = "private" }
}

public struct ShownPlan: Sendable, Equatable, Decodable {
    public var steps: [ShownStep]
    public var inputs: [ShownInput]
    /// The owner's own rules for the task.
    public var rules: String

    public init(steps: [ShownStep], inputs: [ShownInput] = [], rules: String = "") {
        self.steps = steps
        self.inputs = inputs
        self.rules = rules
    }

    var json: IntelligenceJSON {
        .object([
            "steps": .array(steps.map { .object(["text": .string($0.text), "how": .string($0.how.rawValue), "asks": .bool($0.asks)]) }),
            "inputs": .array(inputs.map { .object(["name": .string($0.name), "value": .string($0.value), "changes": .bool($0.changes)]) }),
            "rules": .string(rules),
        ])
    }
}

public struct ShownStep: Sendable, Decodable, Identifiable {
    /// What does the step when the task is repeated.
    public enum How: String, Sendable, Decodable, CaseIterable { case connected, files, browser, heron, app, you }

    /// Only for the list on screen.
    public let id = UUID()
    /// May name a value as `[[amount]]`.
    public var text: String
    public var how: How
    public var asks: Bool

    public init(text: String, how: How, asks: Bool = false) {
        self.text = text
        self.how = how
        self.asks = asks
    }

    private enum CodingKeys: String, CodingKey { case text, how, asks }
}

extension ShownStep: Equatable {
    public static func == (a: ShownStep, b: ShownStep) -> Bool { a.text == b.text && a.how == b.how && a.asks == b.asks }
}

/// A value in the task, by name.
public struct ShownInput: Sendable, Equatable, Decodable, Identifiable {
    public var name: String
    public var value: String
    /// Different each time, or always this value.
    public var changes: Bool
    public var id: String { name }

    public init(name: String, value: String, changes: Bool) {
        self.name = name
        self.value = value
        self.changes = changes
    }
}

public struct LearnedTask: Sendable, Equatable, Decodable, Identifiable {
    public var skill: String
    public var name: String
    public var at: Int
    public var steps: Int
    /// The names of what is different each time.
    public var changes: [String]
    public var id: String { skill }
    public var learned: Date { CoreWire.date(at) }
}

private struct ShownRun: Decodable { var sessionId: String }

public extension CoreClientProtocol {
    /// Every change answers with the new state.
    func showing(_ request: ShowRequest = .state) async throws -> ShowState { try CoreWire.decode(ShowState.self, try await show(request)) }
    /// A practice run or a repeat: the conversation it runs in.
    func startShown(_ request: ShowRequest) async throws -> String { try CoreWire.decode(ShownRun.self, try await show(request)).sessionId }
}
