import Foundation
import Observation

/// One page on the phone, with what the owner did on it and the computer doesn't have yet.
@MainActor
@Observable
public final class OpenPage: Identifiable {
    public let id: Int
    public private(set) var reading: PageReading?
    /// Done here and not yet kept there, the oldest first.
    public private(set) var edits: [PageEdit] = [] { didSet { keepDraft() } }
    /// The computer could not be reached, so the edits wait.
    public private(set) var waits = false
    /// Why the page isn't here, or why an edit was not taken.
    public private(set) var problem: String?
    /// The oldest edit, when only the owner can say where it goes now. The later ones wait behind it.
    public private(set) var unsure: PageEdit?
    /// How many of the oldest edits the computer refused together. They go out again only when the owner says so.
    public private(set) var refused = 0

    @ObservationIgnored private var link: any HeronLink
    @ObservationIgnored private let settle: Duration
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var changed: () -> Void
    /// The page may have changed at the computer since it was read here.
    @ObservationIgnored private var stale = false
    /// A save that got no answer. It may have arrived all the same.
    struct Unanswered: Codable { let before: PageReading; let content: String; let count: Int }
    @ObservationIgnored private var unanswered: Unanswered? { didSet { keepDraft() } }
    /// What outlives the app: the edits, and what they were made on.
    struct Draft: Codable { let reading: PageReading; let edits: [PageEdit]; let unanswered: Unanswered? }
    @ObservationIgnored private let drafted: (Draft?) -> Void

    init(_ id: Int, link: any HeronLink, settle: Duration, draft: Draft? = nil, drafted: @escaping (Draft?) -> Void = { _ in }, changed: @escaping () -> Void) {
        (self.id, self.link, self.settle, self.drafted, self.changed) = (id, link, settle, drafted, changed)
        if let draft { (reading, edits, unanswered, stale, waits) = (draft.reading, draft.edits, draft.unanswered, true, true) }
    }

    private func keepDraft() { drafted(edits.isEmpty ? nil : reading.map { Draft(reading: $0, edits: edits, unanswered: unanswered) }) }

    /// Its computer was chosen again.
    func follow(_ link: any HeronLink) { self.link = link }

    /// The page as the owner sees it: what the computer has, with the edits in it.
    public var content: String { reading.map { PageEdit.apply(edits, to: $0.content, $0.artifact.shape) } ?? "" }

    public var table: PageTable? { reading?.artifact.shape == .tracker ? PageTable(content) : nil }

    /// Reads it, and saves what waited. What the owner did stays on top of whatever Heron changed.
    func load() async {
        guard saving == nil else { return }
        guard edits.isEmpty || refused > 0 else {
            stale = true
            return save()
        }
        do {
            let fresh = try await link.page(id)
            // An edit made meanwhile reads it again if it has to.
            guard saving == nil else { return }
            reading = fresh
            if refused == 0 { problem = nil }
        } catch is CancellationError { return } catch {
            if reading == nil { problem = PhoneModel.describe(error) }
            return
        }
        if !edits.isEmpty, refused == 0 { save() }
    }

    /// Send the edits again after a save that failed without losing them.
    public func retry() {
        guard !edits.isEmpty else { return }
        problem = nil
        save()
    }

    public func change(_ edit: PageEdit) {
        guard reading != nil else { return }
        problem = nil
        edits.append(edit)
        save()
    }

    // MARK: What only the owner can say

    /// The lines the owner can choose from for `unsure`.
    public var choices: PageTable? { reading.flatMap { PageTable($0.content) } }

    /// This is the line that was meant.
    public func means(_ row: Int) {
        guard saving == nil, let edit = unsure, let table = choices, table.rows.indices.contains(row) else { return }
        settled(edit.moved(to: table.key(row)))
    }

    /// The line is not on the page yet.
    public func addAgain() {
        guard saving == nil, case .addAgain(let cells) = unsure else { return }
        settled(.add(cells))
    }

    /// Drops the edit nobody can place, or the ones the computer refused.
    public func leaveOut() {
        guard saving == nil, unsure != nil || refused > 0 else { return }
        settled(nil)
    }

    private func settled(_ edit: PageEdit?) {
        if let edit { edits[0] = edit } else { edits.removeFirst(max(refused, 1)) }
        (unsure, problem) = (nil, nil)
        save()
    }

    private func save() {
        guard saving == nil else { return }
        refused = 0
        saving = Task {
            await keep()
            saving = nil
            changed()
        }
    }

    private func keep() async {
        var tries = 0
        while !edits.isEmpty, reading != nil {
            // A few quick ticks go together.
            try? await Task.sleep(for: settle)
            // What may have arrived is not sent again before the page was read.
            if stale || unanswered != nil {
                guard await refresh() else { return waits = true }
            }
            guard let now = reading, !edits.isEmpty else { break }
            let kind = now.artifact.shape, (content, sent) = PageEdit.fitting(edits, to: now.content, kind)
            if sent == 0 {
                (unsure, waits) = (edits[0], false)
                return
            }
            unsure = nil
            if PageEdit.same(content, now.content, kind) {
                edits.removeFirst(sent)
                continue
            }
            // Noted first, because the app may be closed before the answer comes.
            unanswered = Unanswered(before: now, content: content, count: sent)
            do {
                let version = try await link.change(page: id, base: now.artifact.version, content: content)
                reading?.content = content
                reading?.artifact.version = version
                edits.removeFirst(sent)
                (unanswered, waits, tries) = (nil, false, 0)
            } catch LinkError.changed where tries < 4 {
                // Heron or another device was faster. The edits go onto what is there now.
                tries += 1
                (unanswered, stale) = (nil, true)
            } catch {
                switch error as? LinkError {
                // The computer did answer.
                case .changed?: (unanswered, stale) = (nil, true)
                case .refused?: (unanswered, refused) = (nil, sent)
                case .busy?, .notPaired?: unanswered = nil
                default: break
                }
                tries += 1
                if [.unreachable, .anotherComputer].contains(error as? LinkError) {
                    if tries > 4 { return waits = true }
                    continue
                }
                // Keep the edits: a full relay, a refusal or a conflict that keeps coming is not a reason to throw the work away.
                waits = false
                problem = PhoneModel.describe(error)
                return
            }
        }
        (waits, unsure) = (false, nil)
    }

    /// Reads the page again and finds out what became of a save without an answer. False when the computer doesn't answer.
    private func refresh() async -> Bool {
        guard let fresh = try? await link.page(id) else { return false }
        if let asked = unanswered {
            let kind = fresh.artifact.shape, next = asked.before.artifact.version + 1
            if PageEdit.same(fresh.content, asked.content, kind) { edits.removeFirst(asked.count) } else if fresh.artifact.version > next {
                // Somebody else saved since. The version after the one it was made on tells whether it arrived.
                if let then = try? await link.page(id, version: next) {
                    if PageEdit.same(then.content, asked.content, kind) { edits.removeFirst(asked.count) }
                } else {
                    edits.replaceSubrange(..<asked.count, with: PageEdit.left(of: Array(edits.prefix(asked.count)), before: asked.before.content, now: fresh.content))
                }
            }
            unanswered = nil
        }
        (reading, stale) = (fresh, false)
        return true
    }
}

/// What was done on the pages of one computer and is not saved there yet, in a file.
@MainActor
private final class PageDrafts {
    let file: URL
    private var all: [Int: OpenPage.Draft] = [:]
    private var isRead = false
    private var isGone = false

    init(_ file: URL) { self.file = file }

    /// What an earlier run of the app left. Nil once it was given out, and while the locked phone keeps the file shut.
    func open() -> [Int: OpenPage.Draft]? {
        guard !isRead else { return nil }
        if FileManager.default.fileExists(atPath: file.path) {
            guard let data = try? Data(contentsOf: file) else { return nil }
            all = (try? JSONDecoder().decode([Int: OpenPage.Draft].self, from: data)) ?? [:]
        }
        isRead = true
        return all
    }

    func set(_ id: Int, _ draft: OpenPage.Draft?) {
        guard !isGone, isRead, draft != nil || all[id] != nil else { return }
        all[id] = draft
        // An older file could add a line twice.
        if all.isEmpty || (try? Outbox.write(JSONEncoder().encode(all), to: file)) == nil { try? FileManager.default.removeItem(at: file) }
    }

    func letGo() { isGone = true }
}

/// The pages of the chosen computer.
@MainActor
@Observable
public final class PagesModel {
    /// The last changed first.
    public private(set) var all: [LittlePage] = []
    public private(set) var isLoaded = false
    /// What the owner asked for, by the conversation it is made in.
    public private(set) var making: [String: String] = [:]
    /// Conversations that ended without a page.
    public private(set) var empty: [String: String] = [:]
    /// Made just now, for the lake to say so.
    public var arrived: LittlePage?
    public var problem: String?
    /// The one that opens first when the pages come up. Nil shows them all.
    @ObservationIgnored var first: Int?

    /// How many float on the lake.
    static let afloat = 2

    @ObservationIgnored private var link: (any HeronLink)?
    @ObservationIgnored private var opened: [Int: OpenPage] = [:]
    @ObservationIgnored private var drafts: PageDrafts?
    /// Pages of other computers with edits that are not saved yet.
    @ObservationIgnored private var aside: [URL: (drafts: PageDrafts, pages: [OpenPage])] = [:]
    @ObservationIgnored private let settle: Duration
    @ObservationIgnored private var soon: Task<Void, Never>?
    /// Conversations that ended while the list could not be read. Nobody knows yet whether they made a page.
    @ObservationIgnored private var ended: Set<String> = []
    @ObservationIgnored private var again: Task<Void, Never>?

    init(settle: Duration = .milliseconds(350)) { self.settle = settle }

    /// Another computer was chosen, or none. `edits` is the file for what waits to be saved there.
    func follow(_ link: (any HeronLink)?, edits file: URL? = nil) {
        if let drafts {
            let unsaved = opened.values.filter { !$0.edits.isEmpty }
            if !unsaved.isEmpty { aside[drafts.file] = (drafts, unsaved) }
        }
        soon?.cancel()
        soon = nil
        again?.cancel()
        (again, ended) = (nil, [])
        self.link = link
        (all, isLoaded, making, empty, arrived, problem, opened) = ([], false, [:], [:], nil, nil, [:])
        drafts = nil
        guard let link, let file else { return }
        if let back = aside.removeValue(forKey: file) {
            drafts = back.drafts
            for page in back.pages where !page.edits.isEmpty {
                page.follow(link)
                opened[page.id] = page
            }
        } else { drafts = PageDrafts(file) }
        restore()
    }

    /// Its computer was removed, or paired again under another name.
    func letGo(of file: URL) {
        aside.removeValue(forKey: file)?.drafts.letGo()
        if drafts?.file == file {
            drafts?.letGo()
            (drafts, opened) = (nil, [:])
        }
    }

    private func restore() {
        for (id, draft) in drafts?.open() ?? [:] where opened[id] == nil { opened[id] = page(id, draft) }
    }

    private func page(_ id: Int, _ draft: OpenPage.Draft? = nil) -> OpenPage? {
        link.map { link in
            OpenPage(id, link: link, settle: settle, draft: draft, drafted: { [drafts] in drafts?.set(id, $0) }) { [weak self] in self?.loadSoon() }
        }
    }

    /// The kept ones that show on the lake, the newest first. Ticking doesn't move them.
    public var floating: [LittlePage] { Array(all.filter(\.pinned).sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }.prefix(Self.afloat)) }

    public func open(_ id: Int) -> OpenPage? {
        if let page = opened[id] { return page }
        restore()
        if opened[id] == nil { opened[id] = page(id) }
        return opened[id]
    }

    private func isCurrent(_ asked: any HeronLink) -> Bool { link.map { ObjectIdentifier($0 as AnyObject) } == ObjectIdentifier(asked as AnyObject) }

    /// One read for changes that come close together: the computer reads every page to answer.
    private func loadSoon() {
        guard soon == nil else { return }
        soon = Task { [weak self, settle] in
            try? await Task.sleep(for: settle)
            guard !Task.isCancelled else { return }
            // What changes from here on needs a read of its own.
            self?.soon = nil
            await self?.load()
        }
    }

    public func load() async { _ = await read() }

    /// False when the list could not be read.
    private func read() async -> Bool {
        guard let link, let now = try? await link.pages(), isCurrent(link) else { return false }
        let over = ended
        ended = []
        (all, isLoaded) = (now, true)
        restore()
        for page in opened.values where page.reading != nil {
            guard let listed = now.first(where: { $0.id == page.id }) else {
                // Deleted at the computer.
                opened[page.id] = nil
                drafts?.set(page.id, nil)
                continue
            }
            if listed.version != page.reading?.artifact.version || page.waits { await page.load() }
        }
        for page in now {
            guard making.removeValue(forKey: page.sessionId) != nil else { continue }
            arrived = page
            // It was asked for to be kept.
            if !page.pinned { await keep(page, true) }
        }
        for session in over { if let words = making.removeValue(forKey: session) { empty[session] = words } }
        return true
    }

    /// Reads the list until it is known what the conversations that ended have made.
    private func readAgain() {
        guard again == nil else { return }
        again = Task { [weak self, settle] in
            var pause = max(settle, .milliseconds(20))
            while !Task.isCancelled {
                try? await Task.sleep(for: pause)
                pause = min(pause * 2, .seconds(30))
                guard !Task.isCancelled, let self else { return }
                if ended.isEmpty { break }
                _ = await read()
            }
            if !Task.isCancelled { self?.again = nil }
        }
    }

    public func keep(_ page: LittlePage, _ kept: Bool) async {
        guard let link else { return }
        do {
            try await link.keep(page: page.id, kept)
            if isCurrent(link), let i = all.firstIndex(where: { $0.id == page.id }) { all[i].pinned = kept }
        } catch { if isCurrent(link) { problem = PhoneModel.describe(error) } }
    }

    func expect(_ words: String, in session: String) {
        making[session] = words
        empty[session] = nil
        ended.remove(session)
    }

    /// Whether an event may have changed a page.
    func take(_ event: HeronEvent) async {
        switch event.type {
        case "artifact_changed": loadSoon()
        case "tool_end" where event.ok != false && ["create_artifact", "update_artifact"].contains(event.name ?? ""): loadSoon()
        case "run_end":
            guard let session = event.sessionId, making[session] != nil else { return }
            ended.insert(session)
            if await !read(), ended.contains(session) { readAgain() }
        default: break
        }
    }

    public func forget(_ session: String) { empty[session] = nil }
}

enum PageNotice { case change, schedule }

extension PhoneModel {
    func pageNotice(_ notice: PageNotice) -> String {
        switch notice {
        case .change: Self.pageChanging(mainName)
        case .schedule: "\(mainName) is setting it up. It asks you before it starts."
        }
    }
}

public extension PhoneModel {
    /// Ask Heron for a page in the owner's words. False when that did not go out.
    func makePage(_ words: String) async -> Bool {
        let wish = words.trimmingCharacters(in: .whitespacesAndNewlines)
        let asked = chosen
        guard !wish.isEmpty, let session = await begin(PageWish.make(wish), to: "heron") else { return false }
        // Another computer was chosen meanwhile. The page is made at the one that was asked.
        guard chosen == asked else { return true }
        pages.expect(wish, in: session)
        // It may be there already.
        await pages.load()
        if transcript?.id == session, transcript?.busy == false { await pages.take(HeronEvent("run_end", session: session)) }
        return true
    }

    func changePage(_ id: Int, _ words: String) async -> Bool {
        let wish = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wish.isEmpty else { return false }
        return await give(PageWish.change(id, wish), to: "heron")
    }

    func keepUpToDate(_ id: Int, _ often: PageWish.Often) async -> Bool { await give(PageWish.keepUp(id, often), to: "heron") }
}
