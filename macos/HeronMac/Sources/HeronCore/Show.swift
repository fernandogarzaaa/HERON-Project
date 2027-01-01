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
    /// The key may have been meant for another field.
    public var isUnsure = false
    /// The sites of the web page it is on and of the frames in between, with spaces. Used to leave pages out, and never kept.
    public var host: String

    public init(window: FrontWindow, name: String = "", isSecret: Bool = false, host: String = "") {
        self.window = window
        self.name = name
        self.isSecret = isSecret
        self.host = host
    }
}

/// What is left out of a showing, checked before a name is read or a key is kept. The core checks again.
public struct ShowLimits: Sendable, Equatable {
    /// The owner's own list, by bundle id.
    public var exclude: [String]
    /// The owner wants no browser in this showing.
    public var skipsBrowsers: Bool

    public init(exclude: [String] = [], skipsBrowsers: Bool = false) {
        self.exclude = exclude
        self.skipsBrowsers = skipsBrowsers
    }

    static let browsers = ["safari", "chrome", "chromium", "firefox", "edgemac", "brave", "thebrowser", "opera", "vivaldi", "duckduckgo", "orion"]
    /// Terminals, remote screens and virtual machines: a password typed there is in no password field.
    static let terminals = ["com.apple.terminal", "iterm", "ghostty", "warp", "kitty", "alacritty", "wezterm", "hyper", "tabby", "raphaelamorim", "termius", "royaltsx", "screensharing", "remotedesktop", "teamviewer", "anydesk", "microsoft.rdc", "vncviewer", "p5sys.jump", "parallels.desktop", "vmware.fusion", "utmapp"]
    /// Editors with a terminal inside.
    static let editors = ["vscode", "vscodium", "todesktop", "cursor", "windsurf", "jetbrains", "android.studio", "dev.zed", "panic.nova"]
    static let sites = ["bank", "health", "patient", "pharmacy", "paypal"]
    static let signIns: Set<String> = ["login", "signin", "auth", "accounts", "sso", "idp"]

    public static func isBrowser(_ bundle: String) -> Bool { has(bundle, browsers) }

    private static func has(_ bundle: String, _ parts: [String]) -> Bool {
        let bundle = bundle.lowercased()
        return parts.contains { bundle.contains($0) }
    }

    /// Whether nothing may be read from this window. Without a title, a private browser window can't be told from another.
    public func leavesOut(_ window: FrontWindow, host: String = "") -> Bool {
        if WatchExclusions.excludes(window, extra: exclude) { return true }
        if Self.isBrowser(window.bundle), skipsBrowsers || window.title.trimmingCharacters(in: .whitespaces).isEmpty { return true }
        return host.lowercased().split(separator: " ").contains { site in
            Self.sites.contains { site.contains($0) } || Self.signIns.contains(String(site.prefix { $0 != "." }))
        }
    }

    /// A password typed in a terminal is typed in no password field, so nothing typed there is kept. In an editor only a
    /// field that has a name, and not a terminal's, is known to be something else.
    public static func isTerminal(_ spot: ShownSpot) -> Bool {
        has(spot.window.bundle, terminals)
            || (has(spot.window.bundle, editors) && (spot.name.trimmingCharacters(in: .whitespaces).isEmpty || spot.name.lowercased().contains("terminal")))
    }
}

/// Decides which field a key belongs to. Keys are heard a moment after they were pressed, and the field is looked up then,
/// so a key counts only when the same field was in use before and after the lookup, and the lookup was quick.
public struct ShowKeys: Sendable {
    /// Longer than this after the key was pressed, the field in use may be another one.
    static let slowest: TimeInterval = 0.1
    /// Keys this soon after a private field may still belong to it.
    static let hold: TimeInterval = 0.5

    private var secretUntil: TimeInterval = -.infinity

    public init() {}

    /// Something private is in use now. Also called while macOS holds the keys back, when none are heard.
    public mutating func sawSecret(at now: TimeInterval) { secretUntil = max(secretUntil, now + Self.hold) }

    /// - Parameters:
    ///   - pressed: when the key was pressed, and `now` when its field was known, both on one clock.
    ///   - field: the field in use, with the window that holds it. Nil when it could not be found.
    ///   - front: the window in front, which is another app's while a small pop-up has the keys.
    ///   - stayed: the same field was still in use after the lookup.
    /// - Returns: the field, marked when it is private or not certain. Nil when the key went to Heron itself.
    public mutating func spot(pressed: TimeInterval, field: ShownSpot?, front: FrontWindow?, stayed: Bool, now: TimeInterval, limits: ShowLimits) -> ShownSpot? {
        guard var spot = field ?? front.map({ ShownSpot(window: $0, isSecret: true) }) else { return nil }
        // The window that is left out is the one to name, so that nothing of it is kept.
        if let front, limits.leavesOut(front) { spot = ShownSpot(window: front, isSecret: true) }
        if spot.isSecret || limits.leavesOut(spot.window, host: spot.host) {
            sawSecret(at: now)
            spot.isSecret = true
        } else if pressed < secretUntil {
            spot.isSecret = true
        } else if !stayed || now - pressed > Self.slowest || pressed > now {
            spot.isUnsure = true
        }
        return spot
    }
}

/// What a showing is worth keeping of what was seen and heard. It is held in memory only, and the core cleans it again.
public struct ShowTape: Sendable {
    static let maxActions = 900
    static let maxTyped = 1_000
    /// Typing this shortly before a private field may have been meant for it.
    static let recall: TimeInterval = 1

    /// What the pill says.
    public enum Status: Sendable, Equatable { case recording, password, terminal, leftOut }

    public private(set) var actions: [ShownAction] = []
    public private(set) var status: Status = .recording
    /// When each character of an action was typed, by the action's place in `actions`.
    private var typedAt: [Int: [TimeInterval]] = [:]
    private let limits: ShowLimits

    public init(limits: ShowLimits = ShowLimits()) { self.limits = limits }

    /// Longer than one task: the showing stops here.
    public var isFull: Bool { actions.count >= Self.maxActions }

    public mutating func click(_ spot: ShownSpot, menu: Bool = false) { add(menu ? .menu : .click, spot) }

    public mutating func drag(_ from: ShownSpot, to: ShownSpot) {
        // Where it was dropped may be a window that is left out.
        add(.drag, from, value: leavesOut(to) ? "" : to.name)
    }

    /// A shortcut, or Return.
    public mutating func key(_ name: String, in spot: ShownSpot, at now: TimeInterval) {
        guard !spot.isSecret else { return hush(spot, at: now) }
        // Return and many shortcuts move the focus on, so only the field's name is in doubt.
        var spot = spot
        if spot.isUnsure { spot.name = "" }
        add(.key, spot, value: name)
    }

    public mutating func type(_ text: String, in spot: ShownSpot, at now: TimeInterval) {
        guard !spot.isSecret, !spot.isUnsure, !ShowLimits.isTerminal(spot) else { return hush(spot, at: now) }
        if typing(in: spot) == nil {
            let before = actions.count
            add(.type, spot)
            guard actions.count > before, actions.last?.did == .type else { return }
        }
        status = .recording
        let last = actions.count - 1
        guard actions[last].value.count < Self.maxTyped else { return }
        let was = actions[last].value.count
        actions[last].value += text
        typedAt[last, default: []] += Array(repeating: now, count: max(actions[last].value.count - was, 0))
    }

    public mutating func backspace(in spot: ShownSpot, at now: TimeInterval) {
        guard !spot.isSecret, !spot.isUnsure, !ShowLimits.isTerminal(spot) else { return hush(spot, at: now) }
        guard let last = typing(in: spot) else { return }
        takeBack(1, from: last)
    }

    /// Something private is being typed: only that much is kept, once. What was typed just before goes too.
    public mutating func hush(_ spot: ShownSpot, at now: TimeInterval) {
        while spot.isSecret, let last = actions.indices.last, actions[last].did == .type {
            let late = (typedAt[last] ?? []).filter { $0 > now - Self.recall }.count
            guard late > 0 else { break }
            takeBack(late, from: last)
            // Cut short, and it shows. An empty one is gone, and the one before it is looked at.
            if last < actions.count {
                if !actions[last].value.hasSuffix("…") { actions[last].value += "…"; typedAt[last]?.append(-.infinity) }
                break
            }
        }
        guard !leavesOut(spot) else { return hide() }
        let terminal = ShowLimits.isTerminal(spot)
        status = terminal ? .terminal : .password
        let line = ShownAction(did: .secret, app: spot.window.app, bundle: spot.window.bundle, window: terminal ? "" : spot.window.title)
        if actions.last != line { append(line) }
    }

    /// What the pill shows while nothing is happening.
    public mutating func look(at window: FrontWindow) { status = limits.leavesOut(window) ? .leftOut : .recording }

    private func leavesOut(_ spot: ShownSpot) -> Bool { limits.leavesOut(spot.window, host: spot.host) }

    private mutating func hide() {
        status = .leftOut
        let line = ShownAction(did: .hidden)
        if actions.last != line { append(line) }
    }

    private mutating func takeBack(_ count: Int, from last: Int) {
        actions[last].value = String(actions[last].value.dropLast(count))
        typedAt[last] = Array((typedAt[last] ?? []).dropLast(count))
        if actions[last].value.isEmpty {
            actions.removeLast()
            typedAt[last] = nil
        }
    }

    private func typing(in spot: ShownSpot) -> Int? {
        guard let last = actions.last, last.did == .type, last.bundle == spot.window.bundle, last.window == spot.window.title,
              last.target == spot.name, !leavesOut(spot) else { return nil }
        return actions.count - 1
    }

    private mutating func add(_ did: ShownAction.Did, _ spot: ShownSpot, value: String = "") {
        guard !leavesOut(spot) else { return hide() }
        status = .recording
        append(ShownAction(did: did, app: spot.window.app, bundle: spot.window.bundle, window: spot.window.title, target: spot.name, value: value))
    }

    private mutating func append(_ action: ShownAction) { if !isFull { actions.append(action) } }
}

/// How a showing is going, for the pill.
public struct ShowProgress: Sendable, Equatable {
    /// Why it has to stop.
    public enum End: Sendable, Equatable { case full, away }
    public var status: ShowTape.Status
    public var end: End?

    public init(status: ShowTape.Status, end: End? = nil) {
        self.status = status
        self.end = end
    }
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
    func start(limits: ShowLimits) -> Bool
    /// While paused nothing is heard.
    func pause(_ on: Bool)
    /// Asked every second.
    func progress() -> ShowProgress
    /// Stops listening and hands over the tape, which is then empty.
    func stop() -> [ShownAction]
}

// MARK: The core's side

/// The routes under `/api/show`. A decision about a recording names the `revision` the owner saw, so the core can
/// refuse it for another one.
public enum ShowRequest: Sendable, Equatable {
    case state
    case record(name: String, actions: [ShownAction])
    case discard(revision: String? = nil)
    /// Deletes every other line, and has the model write the steps from these.
    case steps(keep: [Int], revision: String? = nil)
    case practise(ShownPlan, revision: String? = nil)
    case save(revision: String? = nil)
    case run(skill: String, values: [String: String])
    case forget(skill: String)

    var wire: (method: String, path: String, body: IntelligenceJSON?) {
        switch self {
        case .state: return ("GET", "/show", nil)
        case let .record(name, actions): return ("POST", "/show", .object(["name": .string(name), "actions": .array(actions.map(\.json))]))
        case .discard: return ("DELETE", "/show", nil)
        case let .steps(keep, revision): return ("POST", "/show/steps", Self.body(["keep": .array(keep.map { .number(Double($0)) })], revision))
        case let .practise(plan, revision): return ("POST", "/show/practice", Self.body(plan.fields, revision))
        case let .save(revision): return ("POST", "/show/save", Self.body([:], revision))
        case let .run(skill, values): return ("POST", "/show/learned/\(skill)/run", .object(["values": .object(values.mapValues { .string($0) })]))
        case let .forget(skill): return ("DELETE", "/show/learned/\(skill)", nil)
        }
    }

    var query: [URLQueryItem] {
        guard case let .discard(revision?) = self else { return [] }
        return [URLQueryItem(name: "revision", value: revision)]
    }

    private static func body(_ fields: [String: IntelligenceJSON], _ revision: String?) -> IntelligenceJSON {
        var fields = fields
        if let revision { fields["revision"] = .string(revision) }
        return .object(fields)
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
    /// Names what the core sent of the recording. A core from before this has none.
    public var revision: String?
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

    var fields: [String: IntelligenceJSON] {
        [
            "steps": .array(steps.map { .object(["text": .string($0.text), "how": .string($0.how.rawValue), "asks": .bool($0.asks)]) }),
            "inputs": .array(inputs.map { .object(["name": .string($0.name), "value": .string($0.value), "changes": .bool($0.changes)]) }),
            "rules": .string(rules),
        ]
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
