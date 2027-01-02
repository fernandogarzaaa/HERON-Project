import AppKit
import Foundation
import HeronAvatar
import HeronCore
import Observation

/// One line of the search: a thing to open, or a thing to do.
struct SearchItem: Identifiable {
    let id: String
    let title: String
    let detail: String
    let symbol: String
    /// A character's face instead of the symbol.
    var look: AgentLook?
    let run: @MainActor () -> Void
}

/// What the search knows about a page or a setting: its name, where it is, and other words for it.
private struct SearchEntry {
    let title: String
    let detail: String
    let symbol: String
    var words: String = ""
    let open: @MainActor (AppModel) -> Void

    /// 0 is the best match. nil: none of it fits.
    func rank(_ query: String) -> Int? {
        let name = SearchStore.plain(title), other = SearchStore.plain(words)
        if name == query || other.split(separator: ",").contains(where: { $0.trimmingCharacters(in: .whitespaces) == query }) { return 0 }
        if name.hasPrefix(query) { return 1 }
        if SearchStore.startsAWord(query, in: name) { return 2 }
        if SearchStore.startsAWord(query, in: other) { return 3 }
        return nil
    }
}

/// "remind me to pay the internet on monday", read into what to do and the day.
struct Reminder: Equatable {
    var title: String
    var day: Date?
    /// The words named an hour too, which a to-do can't hold: Heron sets that reminder.
    var hasTime = false

    static func read(_ words: String) -> Reminder? {
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = ["remind me to ", "remind me about ", "add a to-do to ", "add a task to ", "to-do: ", "todo: "].first(where: { text.lowercased().hasPrefix($0) }) else { return nil }
        var title = String(text.dropFirst(start.count)).trimmingCharacters(in: .whitespaces)
        var day: Date?, hasTime = false
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue),
           let match = detector.matches(in: title, range: NSRange(title.startIndex..., in: title)).last, let range = Range(match.range, in: title) {
            day = match.date
            hasTime = title[range].range(of: #"\d\s?(am|pm|a\.m|p\.m)\b|\d:\d\d|\bat \d|noon|midnight|o['’]clock|morning|afternoon|evening|tonight|\d+ (minute|hour)"#, options: [.regularExpression, .caseInsensitive]) != nil
            title = String(title[..<range.lowerBound]) + String(title[range.upperBound...])
            title = title.trimmingCharacters(in: .whitespaces)
            // The word that led to the day goes with it.
            for word in [" on", " by", " at", " before", " for"] where title.lowercased().hasSuffix(word) { title = String(title.dropLast(word.count)); break }
            while title.contains("  ") { title = title.replacingOccurrences(of: "  ", with: " ") }
        }
        title = title.trimmingCharacters(in: CharacterSet(charactersIn: " .,"))
        return title.isEmpty ? nil : Reminder(title: title, day: day, hasTime: hasTime)
    }

    /// The day as the core keeps it.
    var due: String? { day.map { Fmt.format("yyyy-MM-dd", $0) } }
}

/// ⌘K: one box that opens every page, setting, chat, file, person and agent, and does the small things you can say.
@MainActor
@Observable
final class SearchStore {
    private unowned let model: AppModel
    private(set) var isOpen = false
    var query = "" { didSet { if query != oldValue { changed() } } }
    /// The line the arrow keys stand on.
    var marked = 0
    private(set) var files: [LibraryMatch] = []
    private(set) var problem: String?
    @ObservationIgnored private var look: Task<Void, Never>?

    init(model: AppModel) { self.model = model }

    func open() {
        guard model.canSearch else { return }
        query = ""
        problem = nil
        isOpen = true
        Task { [weak model] in if let model { await Self.loadWhatItFinds(model) } }
    }

    func close() {
        isOpen = false
        look?.cancel()
        files = []
    }

    /// Pages that load only when they are opened may not have been yet.
    private static func loadWhatItFinds(_ model: AppModel) async {
        await model.chat.loadSessions()
        if model.projects.loadState == .idle { await model.projects.load() }
        if !model.bills.hasLoaded { await model.bills.load() }
        if !model.followUps.hasLoaded { await model.followUps.load() }
    }

    private func changed() {
        marked = 0
        files = []
        problem = nil
        look?.cancel()
        let words = query
        guard Self.plain(words).count >= 2 else { return }
        look = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            await self.findFiles(words)
        }
    }

    /// Only in what the owner let Heron index on this Mac. Nothing leaves it.
    private func findFiles(_ words: String) async {
        let client = model.client
        guard case .status(let status)? = try? await client.library(.status), status.enabled, let scope = status.scopeRevision,
              let text = LibraryQuery(words, scopeRevision: scope),
              case .results(let page)? = try? await client.library(.search(query: text, source: .mac)),
              !Task.isCancelled, query == words, page.scopeRevision == scope else { return }
        files = Array(page.matches.filter { [.file, .folder, .document].contains($0.kind) }.prefix(4))
    }

    // MARK: What it shows

    var items: [SearchItem] {
        let words = Self.plain(query)
        guard !words.isEmpty else { return start }
        var found = commands(words)
        found += entries.compactMap { entry in entry.rank(words).map { (entry, $0) } }
            .enumerated().sorted { ($0.element.1, $0.offset) < ($1.element.1, $1.offset) }.prefix(6)
            .map { item($0.element.0) }
        // What was meant exactly comes first: a page by its name before a chat that only mentions it.
        found += things(words)
        return found
    }

    /// Before anything is typed: the places, and the last chats.
    private var start: [SearchItem] {
        Place.allCases.map { place in
            SearchItem(id: "place-\(place.rawValue)", title: place.title, detail: place.front.purpose, symbol: place.symbol) { [model] in
                if place == .settings { model.openSettingsList() } else { model.go(place.front) }
            }
        } + model.chat.sessions.prefix(3).map(chat)
    }

    private func item(_ entry: SearchEntry) -> SearchItem {
        SearchItem(id: "\(entry.detail)/\(entry.title)", title: entry.title, detail: entry.detail, symbol: entry.symbol) { [model] in entry.open(model) }
    }

    private func chat(_ s: SessionSummary) -> SearchItem {
        SearchItem(id: "chat-\(s.id)", title: ChatHistory.title(s), detail: "Chat · \(HomeWords.moment(s.updatedAt))", symbol: "bubble.left") { [model] in
            Task { await model.openConversation(s.id) }
        }
    }

    /// Things with a name of their own.
    private func things(_ words: String) -> [SearchItem] {
        func fits(_ text: String) -> Bool { Self.plain(text).contains(words) }
        var out: [SearchItem] = []
        out += model.agents.agents.filter { fits($0.name) || fits($0.identity.title) }.prefix(3).map { agent in
            SearchItem(id: "agent-\(agent.id)", title: agent.name, detail: "Agent", symbol: "person", look: model.looks.look(of: agent.id)) { [model] in
                model.desk.openProfile(agent.id)
                model.go(.agents)
            }
        }
        out += model.projects.rows.filter { fits($0.project.name) }.prefix(3).map { row in
            SearchItem(id: "project-\(row.project.id)", title: row.project.name, detail: "Project", symbol: "folder") { [model] in Task { await model.openProject(row.project.id) } }
        }
        out += model.chat.sessions.filter { fits($0.title) }.prefix(5).map(chat)
        out += model.artifacts.artifacts.filter { fits($0.title) }.prefix(3).map { a in
            SearchItem(id: "made-\(a.id)", title: a.title, detail: "Everything made", symbol: Destination.artifacts.symbol) { [model] in Task { await model.openArtifact(a.id) } }
        }
        out += files.map { f in
            SearchItem(id: "file-\(f.location)-\(f.title)", title: f.title, detail: "File · \((f.location as NSString).deletingLastPathComponent)", symbol: f.kind == .folder ? "folder" : "doc.text") { [weak self] in self?.reveal(f) }
        }
        out += model.bills.list.bills.filter { fits($0.name) }.prefix(3).map { b in
            SearchItem(id: "bill-\(b.id)", title: b.name, detail: "Money" + ((b.events.first ?? b.next).map { " · \(BillDay.text($0.day))" } ?? ""), symbol: "creditcard") { [model] in model.go(.bills) }
        }
        let people = Dictionary(grouping: model.followUps.list.open.filter { fits($0.who) }, by: \.who)
        out += people.keys.sorted().prefix(3).map { who in
            SearchItem(id: "person-\(who)", title: who, detail: "Waiting on others · \(people[who]?.first?.what ?? "")", symbol: "person.crop.circle") { [model] in model.go(.followUps) }
        }
        out += model.tasks.yours.filter { fits($0.title) }.prefix(3).map { t in
            SearchItem(id: "task-\(t.id)", title: t.title, detail: "To-do", symbol: Destination.tasks.symbol) { [model] in model.go(.tasks) }
        }
        out += model.schedules.schedules.filter { fits($0.name) }.prefix(3).map { s in
            SearchItem(id: "schedule-\(s.id)", title: s.name, detail: "On a schedule · \(s.trigger)", symbol: Destination.schedules.symbol) { [model] in model.go(.schedules) }
        }
        return out
    }

    /// Shows the file in the Finder. It opens nothing by itself.
    private func reveal(_ match: LibraryMatch) {
        let path = (match.location as NSString).expandingTildeInPath
        if path.hasPrefix("/"), FileManager.default.fileExists(atPath: path) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        } else {
            model.openSettings(.connections)
        }
    }

    // MARK: What it does

    private func command(_ id: String, _ title: String, _ detail: String, _ symbol: String, look: AgentLook? = nil, run: @escaping @MainActor (AppModel) -> Void) -> SearchItem {
        SearchItem(id: "do-\(id)", title: title, detail: detail, symbol: symbol, look: look) { [model] in run(model) }
    }

    private func commands(_ words: String) -> [SearchItem] {
        if let reminder = Reminder.read(query), reminder.hasTime, let day = reminder.day {
            let asked = query.trimmingCharacters(in: .whitespacesAndNewlines)
            return [command("remind", "Remind me to \(reminder.title)", "\(model.agentName) sets it for \(Fmt.format("EEEE, MMMM d", day)) at \(Fmt.time(day))", "bell") { model in
                Task { await model.ask(asked) }
            }]
        }
        if let reminder = Reminder.read(query) {
            let when = reminder.day.map { "To-do, due \(Fmt.format("EEEE, MMMM d", $0))" } ?? "To-do, without a day"
            return [command("remind", "Remind me to \(reminder.title)", when, "bell") { model in
                Task {
                    model.tasks.newTitle = reminder.title
                    await model.tasks.add(due: reminder.due)
                    model.go(.tasks)
                }
            }]
        }
        var out: [SearchItem] = []
        let name = Self.plain(model.agentName)
        let isDark = ["dark", "dark mode", "dark mode on", "turn on dark mode", "light mode off"].contains(words)
        let isLight = ["light", "light mode", "light mode on", "dark mode off", "turn off dark mode"].contains(words)
        if isDark { out.append(command("dark", "Turn on dark mode", "Settings · Look", "moon") { $0.preferences.appearance = .dark }) }
        if isLight { out.append(command("light", "Turn on light mode", "Settings · Look", "sun.max") { $0.preferences.appearance = .light }) }
        if words.hasPrefix("pause"), "pause \(name)".hasPrefix(words) || words == "pause heron", !model.paused {
            out.append(command("pause", "Pause \(model.agentName)", "It starts nothing by itself until you resume it", "pause.circle") { model in Task { await model.setPaused(true) } })
        }
        if words.hasPrefix("resume"), "resume \(name)".hasPrefix(words) || words == "resume heron", model.paused {
            out.append(command("resume", "Resume \(model.agentName)", "It starts work by itself again", "play.circle") { model in Task { await model.setPaused(false) } })
        }
        if ["new chat", "new conversation", "start a chat"].contains(where: { $0.hasPrefix(words) }) && words.count > 2 {
            out.append(command("chat", "New chat", "With \(model.agentName)", "square.and.pencil") { $0.newConversation() })
        }
        if words == "call" || words.hasPrefix("call ") {
            let who = words.dropFirst(5)
            let agents = model.agents.agents.filter { agent in who.isEmpty || ([agent.name] + agent.callNames).contains { Self.plain($0).hasPrefix(who) } }
            out += agents.prefix(3).map { agent in
                command("call-\(agent.id)", "Call \(agent.name)", "A spoken conversation on screen", "phone", look: model.looks.look(of: agent.id)) { model in Task { await model.startCall(with: agent) } }
            }
        }
        if "plan my day".hasPrefix(words) && words.count > 2 || words == "prep my day" {
            out.append(command("plan", "Plan my day", "A new chat with your calendar and to-dos", "calendar") { model in Task { await model.prepMyDay() } })
        }
        return out
    }

    /// Sends the words to Heron in a new chat. It asks as always before it sends, pays or deletes anything.
    func ask() {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        close()
        Task { await model.ask(words) }
    }

    func choose(_ item: SearchItem) {
        close()
        item.run()
    }

    func chooseMarked() {
        let all = items
        if all.indices.contains(marked) { choose(all[marked]) } else { ask() }
    }

    /// The last line is "Ask Heron".
    func move(_ step: Int) { marked = min(max(marked + step, 0), query.isEmpty ? max(0, items.count - 1) : items.count) }

    // MARK: Pages and settings

    private var entries: [SearchEntry] {
        let agent = model.agentName
        var all = Destination.allCases.filter { $0 != .settings }.map { page in
            SearchEntry(title: page.title, detail: page == page.place.front ? page.purpose : "\(page.place.title) · \(page.purpose)", symbol: page.symbol,
                        words: [page.formerName, page == .inbox ? "needs you, approvals" : page == .plugins ? "extensions, mcp" : page == .activity ? "undo, history, log" : page == .bills ? "crypto, coins, trade, bank, statements, subscriptions, spending" : nil].compactMap { $0 }.joined(separator: ", ")) { $0.go(page) }
        }
        all.append(SearchEntry(title: "Settings", detail: "How \(agent) works for you", symbol: "gearshape", words: "preferences, options") { $0.openSettingsList() })
        let tabs: [(SettingsTab, String)] = [
            (.general, "updates, working folder, backup, startup"), (.heron, "persona, personality, avatar, rename, heron"), (.appearance, "appearance, theme, colour, color"),
            (.model, "model, sign in, claude, chatgpt, codex, openai, anthropic, gemini, api key, provider, subscription"), (.permissions, "rules, always allow"),
            (.connections, "connections, gmail, google, email, calendar, bank, gcash, maya, crypto, binance, wallet, microsoft, teams, outlook, onedrive, slack, drive"),
            (.phone, "phone, telegram, pair, face id, whatsapp"), (.usage, "usage, tokens, cost, spending"), (.voice, "talk, speech, microphone, kokoro"),
            (.agentLink, "camera, screen, watch"), (.virtualMachine, "vm"), (.headsUps, "notifications, morning brief, quiet hours, urgent mail, meetings, do not disturb"),
        ]
        all += tabs.map { tab, words in SearchEntry(title: tab.title, detail: "Settings", symbol: tab.symbol, words: words) { $0.openSettings(tab) } }
        let single: [(String, SettingsTab, String, String)] = [
            ("Text size", .appearance, "textformat.size", "font, larger, bigger, letters, zoom"),
            ("Light or dark", .appearance, "circle.lefthalf.filled", "dark mode, night"),
            ("Which websites \(agent) may use", .permissions, "globe", "internet, sites, network, allowlist"),
            ("When \(agent) asks you", .permissions, "hand.raised", "ask first, approve, automatic"),
            ("Unrestricted mode", .permissions, "exclamationmark.shield", "sandbox"),
            ("Connect an AI or sign in", .model, "person.badge.key", "sign in, log in, claude, chatgpt, codex, gemini"),
            ("Models on this Mac", .model, "desktopcomputer", "ollama, lm studio, local, offline"),
            ("Check for updates", .general, "arrow.down.circle", "version, update, new version"),
            ("Move \(agent) to another Mac", .general, "externaldrive", "backup, restore, export"),
            ("Keep working while I'm away", .general, "moon", "sleep, awake, background"),
            ("Delete old conversations", .general, "trash", "privacy, history, expire"),
            ("Run setup again", .general, "arrow.counterclockwise", "first run, onboarding"),
            ("Open \(agent) from any app", .general, "keyboard", "shortcut, hotkey, quick heron"),
            ("Spending limits", .usage, "creditcard", "budget, cost, money"),
            ("Clone a voice", .voice, "waveform", "my voice, record"),
        ]
        all += single.map { title, tab, symbol, words in SearchEntry(title: title, detail: "Settings · \(tab.title)", symbol: symbol, words: words) { $0.openSettings(tab) } }
        all.append(SearchEntry(title: "While you were away", detail: "What was done without you", symbol: "clock.arrow.circlepath", words: "recap, replay my day") { model in Task { await model.recap.openNow() } })
        all.append(SearchEntry(title: "Your year with \(agent)", detail: "A picture to share", symbol: "sparkles", words: "recap, statistics") { $0.recap.showsYear = true })
        all.append(SearchEntry(title: "Find your way around", detail: "What each page is for", symbol: "map", words: "help, guide, tour") { $0.showsWayAround = true })
        return all
    }

    // MARK: Words

    /// Small letters, no accents, one space.
    nonisolated static func plain(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "’", with: "'").split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    nonisolated static func startsAWord(_ query: String, in text: String) -> Bool {
        text.hasPrefix(query) || text.contains(" \(query)") || text.contains("-\(query)")
    }
}
