import CryptoKit
import Foundation

/// What the widgets and the Watch show of the chosen computer. Job titles, commands and file names never go in here:
/// a widget can be seen on a locked phone.
public struct Glance: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case waiting, working, resting }

    public struct Agent: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var name: String
        public var state: State
        /// File names of its pictures: the face, and waving while it waits.
        public var face: String?
        public var figure: String?

        public init(id: String, name: String, state: State) { (self.id, self.name, self.state) = (id, name, state) }
    }

    /// A question, with the kind of thing it is about and nothing of what it says. Only the Watch app shows it.
    public struct Ask: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        /// The agent's id.
        public var agent: String
        public var words: String

        public init(id: String, agent: String, words: String) { (self.id, self.agent, self.words) = (id, agent, words) }
    }

    /// File names of Heron's pictures.
    public struct Heron: Codable, Equatable, Sendable {
        public var waving: String
        public var fishing: String
        /// While the computer can't be reached.
        public var sleeping: String
        /// With nothing to do. nil in what an older app left.
        public var resting: String?

        public init(waving: String, fishing: String, sleeping: String, resting: String? = nil) { (self.waving, self.fishing, self.sleeping, self.resting) = (waving, fishing, sleeping, resting) }

        var all: [String] { [waving, fishing, sleeping, resting].compactMap { $0 } }
    }

    /// What there is to say at a moment.
    public enum News: Sendable { case needs, working, quiet, old }

    /// The phone's id at the computer this is about.
    public var computer: String
    /// When the computer said it.
    public var at: Date
    public var waiting: Int
    public var working: Int
    /// Jobs that really finished. Nil when the computer didn't say.
    public var finished: Int?
    /// Those who wait first, then those at work. Empty when only the numbers are known.
    public var agents: [Agent]
    public var asks: [Ask]
    public var heron: Heron?

    public init(computer: String, at: Date, waiting: Int, working: Int, finished: Int? = nil, agents: [Agent] = [], asks: [Ask] = []) {
        (self.computer, self.at, self.waiting, self.working, self.finished, self.agents, self.asks) = (computer, at, waiting, working, finished, agents, asks)
    }

    /// Older numbers are not shown.
    public static let lasts: TimeInterval = 3600
    public var ends: Date { at.addingTimeInterval(Self.lasts) }

    public func news(at now: Date = .now) -> News { now >= ends ? .old : waiting > 0 ? .needs : working > 0 ? .working : .quiet }

    /// The same but for the time.
    public var mainTalkLabel: String {
        let name = agents.first { $0.id == "heron" }?.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let name, !name.isEmpty else { return "Talk to your main assistant" }
        return "Talk to \(name)"
    }

    public func says(_ other: Glance) -> Bool {
        var other = other
        other.at = at
        return other == self
    }

    /// Take the numbers from a notification. They don't say who, so names and questions go. False when it is no news.
    public mutating func hear(working: Int, waiting: Int, from computer: String, at time: Date, now: Date = .now) -> Bool {
        guard computer == self.computer, time > at, (0...999).contains(working), (0...999).contains(waiting) else { return false }
        (self.working, self.waiting, at) = (working, waiting, min(time, now))
        // Nor how many jobs finished, and the old number is not news.
        (agents, asks, finished) = ([], [], nil)
        return true
    }

    /// The character on the lake: who waits, or Heron.
    public func figure(at now: Date = .now) -> String? {
        switch news(at: now) {
        case .needs: agents.first { $0.state == .waiting }?.figure ?? heron?.waving
        case .working: heron?.fishing
        case .quiet: heron?.resting ?? heron?.sleeping
        case .old: heron?.sleeping
        }
    }

    public var pictures: Set<String> {
        var all = Set(agents.flatMap { [$0.face, $0.figure] }.compactMap { $0 } + (heron?.all ?? []))
        for figure in scenicFigures { for sky in LakeSky.allCases { all.insert(Self.scenic(figure, sky)) } }
        return all
    }

    /// Who is also drawn standing by the lake: Heron, and whoever `figure(at:)` shows while someone waits.
    public var scenicFigures: [String] {
        [agents.first { $0.state == .waiting }?.figure].compactMap { $0 } + (heron?.all ?? [])
    }

    /// The name of that picture at one hour. It follows from the figure's own, so nothing more is written down or sent.
    public static func scenic(_ figure: String, _ sky: LakeSky) -> String { GlanceStore.name(for: "lake2|\(figure)|\(sky.rawValue)") }

    public var needsWords: String { waiting == 1 ? "1 needs you" : "\(waiting) need you" }
    public var workingWords: String { "\(working) working" }
    public var finishedWords: String? { finished.flatMap { $0 == 0 ? nil : $0 == 1 ? "1 job finished" : "\($0) jobs finished" } }
}

/// Where the app leaves it for the widgets, in the folder they share.
public struct GlanceStore: Sendable {
    private let folder: URL

    public init(folder: URL) { self.folder = folder }

    /// Every part names the app group in its Info.plist. Nil when it has none.
    public init?(group: String? = Bundle.main.object(forInfoDictionaryKey: "HeronGroup") as? String) {
        guard let group, let shared = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        folder = shared.appending(path: "glance", directoryHint: .isDirectory)
    }

    private var file: URL { folder.appending(path: "glance.json") }

    public func read() -> Glance? { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Glance.self, from: $0) } }

    @discardableResult
    public func write(_ glance: Glance) -> Bool {
        guard let data = try? JSONEncoder().encode(glance) else { return false }
        return put(data, at: file)
    }

    /// Forget everything, pictures too.
    public func clear() { try? FileManager.default.removeItem(at: folder) }

    /// Forget what is about a computer that is no longer paired, or no longer the chosen one. Looking at the demo changes
    /// nothing. True when something was forgotten.
    public func follow(chosen: String?, paired: [String]) -> Bool {
        guard let kept = read()?.computer else { return false }
        if paired.contains(kept), chosen == kept || !paired.contains(chosen ?? "") { return false }
        clear()
        return true
    }

    // MARK: Pictures

    /// The same words always give the same name, so a picture is drawn and sent once.
    public static func name(for words: String) -> String { SHA256.hash(data: Data(words.utf8)).map { String(format: "%02x", $0) }.joined() + ".png" }

    /// Names also come from the other device, so nothing else is taken for one.
    static func isName(_ name: String) -> Bool { name.count == 68 && name.hasSuffix(".png") && name.dropLast(4).allSatisfy { $0.isASCII && $0.isHexDigit } }

    /// The picture's file, if it is there.
    public func picture(_ name: String) -> URL? {
        let url = folder.appending(path: name)
        return Self.isName(name) && FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    public func missing(_ glance: Glance) -> [String] { glance.pictures.filter { Self.isName($0) && picture($0) == nil }.sorted() }

    @discardableResult
    public func add(_ picture: Data, named name: String) -> Bool { Self.isName(name) && put(picture, at: folder.appending(path: name)) }

    /// Remove the pictures nothing shows any more.
    public func tidy(_ glance: Glance) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where Self.isName(name) && !glance.pictures.contains(name) {
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
    }

    private func put(_ data: Data, at url: URL) -> Bool {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (try? data.write(to: url, options: .atomic)) != nil
    }
}

/// The link a widget opens the app with.
public enum GlanceLink {
    public static let needs = URL(string: "heron://needs")!

    /// Exactly that link and nothing more. It can only show what waits.
    public static func isNeeds(_ url: URL) -> Bool { url.absoluteString.lowercased() == needs.absoluteString }
}

/// What the iPhone and the Watch send each other.
public enum GlanceWire {
    public struct Question: Equatable, Sendable {
        public let need: String
        public let computer: String
        public let sentAt: Date

        public init(need: String, computer: String, sentAt: Date = .now) {
            self.need = need
            self.computer = computer
            self.sentAt = sentAt
        }

        public func isCurrent(on selected: String?, at now: Date = .now) -> Bool {
            computer == selected && now.timeIntervalSince(sentAt) < 600
        }

        public func target(on selected: String?, waiting: [String], at now: Date = .now) -> String? {
            isCurrent(on: selected, at: now) && waiting.contains(need) ? need : nil
        }
    }

    public enum Message: Equatable, Sendable {
        /// From the iPhone. Nil when there is no computer any more.
        case glance(Glance?)
        /// From the Watch: the pictures it doesn't have.
        case want([String])
        /// From the Watch: the question to show when the app opens.
        case show(String)
        case question(Question)
    }

    public static func pack(_ message: Message) -> [String: Any] {
        switch message {
        case .glance(let glance): ["glance": glance.flatMap { try? JSONEncoder().encode($0) } ?? Data()]
        case .want(let names): ["want": names]
        case .show(let need): ["show": need]
        case .question(let question): ["show": question.need, "computer": question.computer, "sent": question.sentAt]
        }
    }

    public static func open(_ packed: [String: Any]) -> Message? {
        if let data = packed["glance"] as? Data {
            if data.isEmpty { return .glance(nil) }
            return (try? JSONDecoder().decode(Glance.self, from: data)).map { .glance($0) }
        }
        if let names = packed["want"] as? [String] { return .want(names) }
        if let need = packed["show"] as? String, let computer = packed["computer"] as? String,
           let sent = packed["sent"] as? Date {
            return .question(.init(need: need, computer: computer, sentAt: sent))
        }
        return (packed["show"] as? String).map { .show($0) }
    }
}
