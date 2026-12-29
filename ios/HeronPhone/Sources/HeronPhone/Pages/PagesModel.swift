import Foundation
import Observation

/// One page on the phone, with what the owner did on it and the computer doesn't have yet.
@MainActor
@Observable
public final class OpenPage: Identifiable {
    public let id: Int
    public private(set) var reading: PageReading?
    /// Done here and not yet kept there, the oldest first.
    public private(set) var edits: [PageEdit] = []
    /// The computer could not be reached, so the edits wait.
    public private(set) var waits = false
    /// Why the page isn't here, or why an edit was not taken.
    public private(set) var problem: String?

    @ObservationIgnored private let link: any HeronLink
    @ObservationIgnored private let settle: Duration
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var changed: () -> Void

    init(_ id: Int, link: any HeronLink, settle: Duration, changed: @escaping () -> Void) {
        (self.id, self.link, self.settle, self.changed) = (id, link, settle, changed)
    }

    /// The page as the owner sees it: what the computer has, with the edits in it.
    public var content: String { reading.map { PageEdit.apply(edits, to: $0.content, $0.artifact.shape) } ?? "" }

    public var table: PageTable? { reading?.artifact.shape == .tracker ? PageTable(content) : nil }

    /// Reads it, and saves what waited. What the owner did stays on top of whatever Heron changed.
    func load() async {
        guard saving == nil else { return }
        do {
            reading = try await link.page(id)
            problem = nil
        } catch is CancellationError { return } catch {
            if reading == nil { problem = PhoneModel.describe(error) }
            return
        }
        if !edits.isEmpty { save() }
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

    private func save() {
        guard saving == nil else { return }
        saving = Task {
            await keep()
            saving = nil
            changed()
        }
    }

    private func keep() async {
        var tries = 0
        while !edits.isEmpty, let now = reading {
            // A few quick ticks go together.
            try? await Task.sleep(for: settle)
            let sent = edits.count, kind = now.artifact.shape, content = PageEdit.apply(edits, to: now.content, kind)
            if PageEdit.same(content, now.content, kind) {
                edits.removeFirst(sent)
                continue
            }
            do {
                let version = try await link.change(page: id, base: now.artifact.version, content: content)
                reading?.content = content
                reading?.artifact.version = version
                edits.removeFirst(sent)
                (waits, tries) = (false, 0)
            } catch LinkError.changed where tries < 4 {
                // Heron or another device was faster. The edits go onto what is there now.
                tries += 1
                guard let fresh = try? await link.page(id) else { return waits = true }
                reading = fresh
            } catch LinkError.unreachable {
                // It may have arrived all the same, so it is not sent again before the page was read.
                guard let fresh = try? await link.page(id) else { return waits = true }
                reading = fresh
                if PageEdit.same(fresh.content, content, kind) { edits.removeFirst(sent) } else {
                    tries += 1
                    if tries > 4 { return waits = true }
                }
            } catch {
                // Keep the edits: a full relay, a refusal or a conflict that keeps coming is not a reason to throw the work away.
                waits = false
                problem = PhoneModel.describe(error)
                return
            }
        }
        waits = false
    }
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
    @ObservationIgnored private let settle: Duration
    @ObservationIgnored private var soon: Task<Void, Never>?

    init(settle: Duration = .milliseconds(350)) { self.settle = settle }

    /// Another computer was chosen, or none.
    func follow(_ link: (any HeronLink)?) {
        soon?.cancel()
        soon = nil
        self.link = link
        (all, isLoaded, making, empty, arrived, problem, opened) = ([], false, [:], [:], nil, nil, [:])
    }

    /// The kept ones that show on the lake, the newest first. Ticking doesn't move them.
    public var floating: [LittlePage] { Array(all.filter(\.pinned).sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }.prefix(Self.afloat)) }

    public func open(_ id: Int) -> OpenPage? {
        if let page = opened[id] { return page }
        guard let link else { return nil }
        let page = OpenPage(id, link: link, settle: settle) { [weak self] in self?.loadSoon() }
        opened[id] = page
        return page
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

    public func load() async {
        guard let link, let now = try? await link.pages(), isCurrent(link) else { return }
        (all, isLoaded) = (now, true)
        for page in opened.values where page.reading != nil {
            guard let listed = now.first(where: { $0.id == page.id }) else {
                // Deleted at the computer.
                opened[page.id] = nil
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
    }

    /// Whether an event may have changed a page.
    func take(_ event: HeronEvent) async {
        switch event.type {
        case "artifact_changed": loadSoon()
        case "tool_end" where event.ok != false && ["create_artifact", "update_artifact"].contains(event.name ?? ""): loadSoon()
        case "run_end":
            guard let session = event.sessionId, making[session] != nil else { return }
            await load()
            if let words = making.removeValue(forKey: session) { empty[session] = words }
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
        guard !wish.isEmpty, await give(PageWish.make(wish), to: "heron"), let session = openID else { return false }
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
