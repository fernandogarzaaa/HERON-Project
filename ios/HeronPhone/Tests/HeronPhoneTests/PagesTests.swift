import XCTest
@testable import HeronPhone

/// A computer with one page, where Heron or another device may be faster.
private actor ShelfLink: HeronLink {
    private(set) var reading: PageReading
    private(set) var saves = 0
    private(set) var reads = 0
    private(set) var lists = 0
    var answers = true
    /// The next save arrives, and its answer is lost.
    var losesAnswer = false
    /// What another device makes of the page right after that save.
    private var afterwards: (@Sendable (String) -> String)?
    /// The next reads of the list fail.
    private var badLists = 0
    func failLists(_ count: Int) { badLists = count }
    /// What each version said, once somebody asked to keep them.
    private var versions: [Int: String]?
    func keepVersions() { versions = [:] }
    func page(_ id: Int, version: Int) throws -> PageReading {
        guard let content = versions?[version] else { throw LinkError.refused("This version isn't kept.") }
        return PageReading(artifact: LittlePage(id: id, kind: reading.artifact.shape, title: reading.artifact.title, version: version), content: content)
    }
    func loseAnswer(then edit: @escaping @Sendable (String) -> String) { (losesAnswer, afterwards) = (true, edit) }
    private var said: AsyncThrowingStream<HeronEvent, Error>.Continuation?

    init(_ reading: PageReading) { self.reading = reading }

    func set(answers: Bool) { self.answers = answers }
    func loseAnswer() { losesAnswer = true }
    func write(_ content: String) {
        reading.content = content
        reading.artifact.version += 1
        versions?[reading.artifact.version] = content
    }

    func pages() throws -> [LittlePage] {
        guard answers else { throw LinkError.unreachable }
        if badLists > 0 {
            badLists -= 1
            throw LinkError.unreachable
        }
        lists += 1
        return [reading.artifact]
    }
    func page(_ id: Int) throws -> PageReading {
        guard answers else { throw LinkError.unreachable }
        reads += 1
        return reading
    }
    /// The next save fails this way, and the one after that goes through.
    var failSave: LinkError?
    /// Every save fails this way until it is cleared.
    var failEverySave: LinkError?
    func failNextSave(_ error: LinkError) { failSave = error }
    func failSaves(_ error: LinkError?) { failEverySave = error }

    func change(page id: Int, base: Int, content: String) throws -> Int {
        guard answers else { throw LinkError.unreachable }
        if let failEverySave { throw failEverySave }
        if let failSave {
            self.failSave = nil
            throw failSave
        }
        guard base == reading.artifact.version else { throw LinkError.changed }
        saves += 1
        write(content)
        if losesAnswer {
            losesAnswer = false
            if let afterwards { write(afterwards(reading.content)) }
            throw LinkError.unreachable
        }
        return reading.artifact.version
    }
    func keep(page id: Int, _ kept: Bool) { reading.artifact.pinned = kept }

    func hello() -> Hello { Hello(computer: "one", hosts: [], ready: true, ai: []) }
    func today() -> Today { Today() }
    func workers() -> [Worker] { [] }
    func conversations() -> [Conversation] { [] }
    func transcript(_ id: String) -> Transcript { Transcript(id: id, title: "", messages: [], busy: false, team: false) }
    func needs() -> [Need] { [] }
    func answer(_ need: Need, allow: Bool) {}
    func send(_ message: Outgoing) -> String { "s" }
    func stop(_ session: String) {}
    func notify(at address: PushAddress?) {}
    nonisolated func events(since: Int?) -> AsyncThrowingStream<HeronEvent, Error> { AsyncThrowingStream { _ in } }
}

@MainActor
final class PagesTests: XCTestCase {
    private let packing = PageTable(columns: [.init("Thing"), .init("Packed", "check"), .init("Who", "choice", options: ["Me", "Sam"])], rows: [["Socks", "false", "Me"], ["Socks", "false", "Sam"], ["Map", "false", ""]])

    private func until(_ what: String, _ done: () async -> Bool) async {
        for _ in 0..<500 {
            if await done() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail(what)
    }

    private func shelf(_ kind: LittlePage.Kind, _ content: String, session: String = "") async throws -> (ShelfLink, PagesModel, OpenPage) {
        let link = ShelfLink(PageReading(artifact: LittlePage(id: 7, kind: kind, title: "Trip", sessionId: session), content: content))
        let pages = PagesModel(settle: .milliseconds(20))
        pages.follow(link)
        let page = try XCTUnwrap(pages.open(7))
        await page.load()
        return (link, pages, page)
    }

    // MARK: Edits

    func testAnEditFindsItsRowAfterHeronChangedTheTable() throws {
        let sams = PageEdit.set(packing.key(1), column: "Packed", "true")
        // Heron put a row on top, ticked one, and moved the columns.
        let later = PageTable(columns: [.init("Packed", "check"), .init("Thing"), .init("Who", "choice", options: ["Me", "Sam"])], rows: [["false", "Hat", ""], ["true", "Socks", "Me"], ["false", "Socks", "Sam"], ["false", "Map", ""]])
        let made = try XCTUnwrap(PageTable(PageEdit.apply([sams], to: later.json, .tracker)))
        XCTAssertEqual(made.rows.map { $0[0] }, ["false", "true", "true", "false"])
        let gone = PageTable(columns: packing.columns, rows: [["Map", "false", ""]])
        XCTAssertEqual(PageTable(PageEdit.apply([sams], to: gone.json, .tracker)), gone, "an edit whose row is gone changes nothing")
        let more = PageEdit.apply([.add(["Thing": "Tent"]), .remove(packing.key(2))], to: packing.json, .tracker)
        XCTAssertEqual(PageTable(more)?.rows.last, ["Tent", "false", ""])
        XCTAssertEqual(PageTable(more)?.rows.count, 3)
    }

    func testARowWhoseWordsChangeKeepsItsOtherChanges() {
        let key = packing.key(2)
        let edits: [PageEdit] = [.change(key, ["Thing": "Map of Lisbon", "Packed": "true"])]
        XCTAssertEqual(PageTable(PageEdit.apply(edits, to: packing.json, .tracker))?.rows[2], ["Map of Lisbon", "true", ""])
    }

    func testARowRenamedLikeAnotherKeepsItsOtherChangesToItself() {
        let key = packing.key(2)
        let edits: [PageEdit] = [.change(key, ["Thing": "Socks", "Packed": "true"])]
        XCTAssertEqual(PageTable(PageEdit.apply(edits, to: packing.json, .tracker))?.rows, [["Socks", "false", "Me"], ["Socks", "false", "Sam"], ["Socks", "true", ""]])
    }

    func testAnEditStaysWithItsRowWhenEqualRowsTradePlaces() {
        let swapped = PageTable(columns: packing.columns, rows: [packing.rows[1], packing.rows[0], packing.rows[2]])
        let made = PageTable(PageEdit.apply([.set(packing.key(1), column: "Packed", "true")], to: swapped.json, .tracker))
        XCTAssertEqual(made?.rows, [["Socks", "true", "Sam"], ["Socks", "false", "Me"], ["Map", "false", ""]])
    }

    func testTickingADocumentChangesOneBoxAndNothingElse() {
        let text = "# Plan\n\n- [ ] Tram\n```\n- [ ] Tram\n```\n  * [ ] Tram\n- [X] Castle [ ] late"
        XCTAssertEqual(ArtifactBlock.checks(in: text), ["Tram", "Tram", "Castle [ ] late"])
        XCTAssertEqual(PageEdit.apply([.tick("Tram", nth: 1, true)], to: text, .document), text.replacingOccurrences(of: "  * [ ] Tram", with: "  * [x] Tram"))
        XCTAssertEqual(PageEdit.apply([.tick("Castle [ ] late", nth: 0, false)], to: text, .document), text.replacingOccurrences(of: "[X]", with: "[ ]"))
        XCTAssertEqual(PageEdit.apply([.tick("Boat", nth: 0, true)], to: text, .document), text)
        XCTAssertEqual(PageEdit.apply([.tick("Tram", nth: 0, true)], to: "<p>x</p>", .page), "<p>x</p>")
    }

    // MARK: Saving

    func testQuickTicksGoTogether() async throws {
        let (link, _, page) = try await shelf(.tracker, packing.json)
        for row in 0..<3 { page.change(.set(packing.key(row), column: "Packed", "true")) }
        XCTAssertEqual(page.table?.ticks, LittlePage.Ticks(done: 3, of: 3), "seen at once")
        await until("saved") { page.edits.isEmpty }
        let saves = await link.saves
        XCTAssertEqual(saves, 1)
    }

    func testATickAndAChangeOfHeronsBothStay() async throws {
        let (link, _, page) = try await shelf(.document, "- [ ] Tram\n- [ ] Castle")
        await link.write("- [ ] Museum\n- [ ] Tram\n- [ ] Castle")
        page.change(.tick("Tram", nth: 0, true))
        await until("saved") { page.edits.isEmpty }
        let kept = await link.reading.content
        XCTAssertEqual(kept, "- [ ] Museum\n- [x] Tram\n- [ ] Castle")
        XCTAssertEqual(page.content, kept)
    }

    func testWhatCouldNotBeSavedWaitsForTheComputer() async throws {
        let (link, pages, page) = try await shelf(.document, "- [ ] Tram")
        await link.set(answers: false)
        page.change(.tick("Tram", nth: 0, true))
        await until("waits") { page.waits }
        XCTAssertEqual(page.content, "- [x] Tram")
        await link.set(answers: true)
        await pages.load()
        await until("saved") { page.edits.isEmpty && !page.waits }
        let kept = await link.reading.content
        XCTAssertEqual(kept, "- [x] Tram")
    }

    func testUnsavedEditsStayAfterASaveThatIsNotAConflictOrALostConnection() async throws {
        let (link, _, page) = try await shelf(.document, "- [ ] Tram")
        await link.failNextSave(.relayFull(until: Date().addingTimeInterval(60)))
        page.change(.tick("Tram", nth: 0, true))
        await until("the relay said no") { page.problem != nil }
        XCTAssertEqual(page.edits.count, 1, "the tick is still waiting")
        XCTAssertEqual(page.content, "- [x] Tram")
        XCTAssertFalse(page.waits)
        page.retry()
        await until("saved after the retry") { page.edits.isEmpty && page.problem == nil }
        let afterRelay = await link.reading.content
        XCTAssertEqual(afterRelay, "- [x] Tram")

        await link.failNextSave(.refused("This page is locked."))
        page.change(.tick("Tram", nth: 0, false))
        await until("refused") { page.problem != nil }
        XCTAssertEqual(page.edits.count, 1)
        XCTAssertEqual(page.content, "- [ ] Tram")
        page.retry()
        await until("saved after the refusal") { page.edits.isEmpty }
        let afterRefusal = await link.reading.content
        XCTAssertEqual(afterRefusal, "- [ ] Tram")
    }

    func testAChangeTheComputerRefusesIsNotSentAgainByItselfAndCanBeLeftOut() async throws {
        let (link, pages, page) = try await shelf(.document, "- [ ] Tram\n- [ ] Map")
        await link.failSaves(.refused("This page is locked."))
        page.change(.tick("Tram", nth: 0, true))
        await until("refused") { page.problem != nil }
        XCTAssertEqual(page.refused, 1)
        await link.failSaves(nil)
        await link.write("- [ ] Tram\n- [ ] Map\n- [ ] Socks")
        await pages.load()
        await page.load()
        let saves = await link.saves
        XCTAssertEqual(saves, 0, "a refusal is not asked again")
        XCTAssertEqual(page.content, "- [x] Tram\n- [ ] Map\n- [ ] Socks", "the page goes on being read")
        XCTAssertEqual(page.problem, "This page is locked.")
        page.leaveOut()
        XCTAssertTrue(page.edits.isEmpty)
        XCTAssertNil(page.problem)
        XCTAssertEqual(page.content, "- [ ] Tram\n- [ ] Map\n- [ ] Socks")
        page.change(.tick("Map", nth: 0, true))
        await until("the next change is saved") { page.edits.isEmpty }
        let kept = await link.reading.content
        XCTAssertEqual(kept, "- [ ] Tram\n- [x] Map\n- [ ] Socks")
    }

    private func editsFile() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return try XCTUnwrap(Outbox(folder: folder).pageEdits(for: "one"))
    }

    func testUnsavedChangesComeBackWithTheirComputer() async throws {
        let file = try editsFile(), link = ShelfLink(PageReading(artifact: LittlePage(id: 7, kind: .document, title: "Trip"), content: "- [ ] Tram"))
        let pages = PagesModel(settle: .milliseconds(20))
        pages.follow(link, edits: file)
        let page = try XCTUnwrap(pages.open(7))
        await page.load()
        await link.set(answers: false)
        page.change(.tick("Tram", nth: 0, true))
        await until("it waits") { page.waits }
        pages.follow(ShelfLink(PageReading(artifact: LittlePage(id: 7, kind: .document, title: "Other"), content: "- [ ] Tram")), edits: file.deletingLastPathComponent().appending(path: "other"))
        let other = try XCTUnwrap(pages.open(7))
        await other.load()
        XCTAssertEqual(other.content, "- [ ] Tram", "the change belongs to the first computer")
        await link.set(answers: true)
        pages.follow(link, edits: file)
        await pages.load()
        await until("saved") { pages.open(7)?.edits.isEmpty == true }
        let kept = await link.reading.content
        XCTAssertEqual(kept, "- [x] Tram")
    }

    func testUnsavedChangesOutliveTheAppUntilTheyAreSavedOrTheComputerIsForgotten() async throws {
        for forgets in [false, true] {
            let file = try editsFile(), link = ShelfLink(PageReading(artifact: LittlePage(id: 7, kind: .document, title: "Trip"), content: "- [ ] Tram"))
            let before = PagesModel(settle: .milliseconds(20))
            before.follow(link, edits: file)
            let page = try XCTUnwrap(before.open(7))
            await page.load()
            await link.set(answers: false)
            page.change(.tick("Tram", nth: 0, true))
            await until("it waits") { page.waits }
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
            if forgets {
                before.letGo(of: file)
                try FileManager.default.removeItem(at: file)
                page.retry()
                await until("tried again") { page.waits }
                XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
            }
            await link.set(answers: true)
            let after = PagesModel(settle: .milliseconds(20))
            after.follow(link, edits: file)
            await after.load()
            let again = try XCTUnwrap(after.open(7))
            await again.load()
            await until("nothing waits") { again.edits.isEmpty }
            let kept = await link.reading.content
            XCTAssertEqual(kept, forgets ? "- [ ] Tram" : "- [x] Tram")
            // The file goes just after the last edit is let go.
            await until("saved, so nothing is kept") { !FileManager.default.fileExists(atPath: file.path) }
        }
    }

    func testAConflictThatKeepsComingDoesNotWipeTheEdits() async throws {
        let (link, _, page) = try await shelf(.document, "- [ ] Tram")
        await link.failSaves(.changed)
        page.change(.tick("Tram", nth: 0, true))
        await until("gave up") { page.problem != nil }
        XCTAssertEqual(page.edits.count, 1, "the tick is still there to retry")
        XCTAssertEqual(page.content, "- [x] Tram")
        await link.failSaves(nil)
        page.retry()
        await until("saved after the conflict ended") { page.edits.isEmpty && page.problem == nil }
        let kept = await link.reading.content
        XCTAssertEqual(kept, "- [x] Tram")
    }

    func testALineWhoseAnswerWasLostIsNotAddedTwice() async throws {
        let (link, _, page) = try await shelf(.tracker, packing.json)
        await link.loseAnswer()
        page.change(.add(["Thing": "Tent"]))
        await until("saved") { page.edits.isEmpty }
        let kept = await link.reading.content
        XCTAssertEqual(PageTable(kept)?.rows.count, 4)
    }

    func testAnAddedLineWhoseAnswerWasLostStaysOneLineAfterAnotherChange() async throws {
        let (link, _, page) = try await shelf(.tracker, packing.json)
        await link.loseAnswer { content in
            var table = PageTable(content)!
            table.rows[2][1] = "true"
            return table.json
        }
        page.change(.add(["Thing": "Tent"]))
        await until("saved") { page.edits.isEmpty }
        let kept = await link.reading.content
        XCTAssertEqual(PageTable(kept)?.rows, packing.rows.dropLast() + [["Map", "true", ""], ["Tent", "false", ""]])
    }

    func testAChangeToALineThatCannotBeToldApartIsNotLost() async throws {
        let (link, _, page) = try await shelf(.tracker, packing.json)
        // Meanwhile both lines were given to somebody else.
        var other = packing
        (other.rows[0][2], other.rows[1][2]) = ("Both", "Ann")
        await link.write(other.json)
        page.change(.set(packing.key(1), column: "Packed", "true"))
        try await Task.sleep(for: .milliseconds(400))
        let kept = await link.reading.content
        XCTAssertEqual(PageTable(kept)?.rows, other.rows, "nothing is guessed")
        XCTAssertEqual(page.edits.count, 1, "the change waits for the owner")
        XCTAssertEqual(page.unsure, page.edits.first)
        page.means(1)
        await until("saved") { page.edits.isEmpty && page.unsure == nil }
        let after = await link.reading.content
        XCTAssertEqual(PageTable(after)?.rows, [["Socks", "false", "Both"], ["Socks", "true", "Ann"], ["Map", "false", ""]])
    }

    func testALineNobodyCanConfirmIsOnlyAddedAgainByTheOwner() async throws {
        let (link, _, page) = try await shelf(.tracker, packing.json)
        // The line arrived, and another device gave it another name before this phone could look.
        await link.loseAnswer { $0.replacingOccurrences(of: "Tent", with: "Big tent") }
        page.change(.add(["Thing": "Tent"]))
        await until("asked") { page.unsure == .addAgain(["Thing": "Tent"]) }
        let kept = await link.reading.content
        XCTAssertEqual(PageTable(kept)?.rows.map { $0[0] }, ["Socks", "Socks", "Map", "Big tent"])
        page.leaveOut()
        await until("done") { page.edits.isEmpty && page.unsure == nil }
        let after = await link.reading.content
        XCTAssertEqual(after, kept)
    }

    func testAnEarlierVersionTellsWhetherASaveArrived() async throws {
        let (link, _, page) = try await shelf(.tracker, packing.json)
        await link.keepVersions()
        await link.loseAnswer { $0.replacingOccurrences(of: "Tent", with: "Big tent") }
        page.change(.add(["Thing": "Tent"]))
        await until("saved") { page.edits.isEmpty }
        let kept = await link.reading.content
        XCTAssertEqual(PageTable(kept)?.rows.map { $0[0] }, ["Socks", "Socks", "Map", "Big tent"])
    }

    func testAColumnHeronAddedDoesNotLoseTheRow() {
        let wider = PageTable(columns: packing.columns + [.init("Weight", "number")], rows: packing.rows.map { $0 + ["1"] })
        let made = PageTable(PageEdit.apply([.set(packing.key(2), column: "Packed", "true")], to: wider.json, .tracker))
        XCTAssertEqual(made?.rows[2], ["Map", "true", "", "1"])
    }

    func testChangesCloseTogetherAreReadOnce() async throws {
        let (link, pages, _) = try await shelf(.document, "x")
        for _ in 0..<10 { await pages.take(HeronEvent("artifact_changed")) }
        await until("read") { await link.lists > 0 }
        try await Task.sleep(for: .milliseconds(100))
        let first = await link.lists
        XCTAssertEqual(first, 1)
        await pages.take(HeronEvent("artifact_changed"))
        await until("read again") { await link.lists == 2 }
    }

    // MARK: Asking for one

    func testAPageThatWasAskedForIsKeptOnTheLake() async throws {
        let (link, pages, _) = try await shelf(.document, "x", session: "made-here")
        await pages.load()
        XCTAssertNil(pages.arrived)
        XCTAssertTrue(pages.floating.isEmpty)
        pages.expect("a trip", in: "made-here")
        await pages.take(HeronEvent("tool_end", session: "made-here", name: "create_artifact"))
        await until("kept") { pages.floating.count == 1 }
        XCTAssertEqual(pages.arrived?.id, 7)
        XCTAssertEqual(pages.floating.map(\.id), [7])
        XCTAssertTrue(pages.making.isEmpty)
        let pinned = await link.reading.artifact.pinned
        XCTAssertTrue(pinned)
    }

    func testAFailedReadDoesNotSayThatNoPageWasMade() async throws {
        let (link, pages, _) = try await shelf(.document, "x", session: "made-here")
        pages.expect("a trip", in: "made-here")
        await link.failLists(1)
        await pages.take(HeronEvent("run_end", session: "made-here"))
        XCTAssertTrue(pages.empty.isEmpty, "nobody knows yet")
        XCTAssertEqual(pages.making, ["made-here": "a trip"])
        await until("kept") { pages.floating.count == 1 }
        XCTAssertEqual(pages.arrived?.id, 7)
        XCTAssertTrue(pages.making.isEmpty && pages.empty.isEmpty)
    }

    func testAnAnswerWithoutAPageSaysSo() async throws {
        let (_, pages, _) = try await shelf(.document, "x", session: "elsewhere")
        pages.expect("a trip", in: "s")
        await pages.take(HeronEvent("run_end", session: "other"))
        XCTAssertEqual(pages.making, ["s": "a trip"])
        await pages.take(HeronEvent("run_end", session: "s"))
        XCTAssertEqual(pages.empty, ["s": "a trip"])
        XCTAssertNil(pages.arrived)
    }

    func testTheDemoMakesAPageToTickOff() async throws {
        let model = PhoneModel(vault: MemoryVault())
        model.choose(PhoneModel.demoID)
        model.resume()
        await until("loaded") { model.pages.isLoaded }
        XCTAssertEqual(model.pages.floating.map(\.title), ["Lisbon trip"])
        XCTAssertEqual(model.pages.all.first { $0.id == 2 }?.ticks, LittlePage.Ticks(done: 1, of: 5))
        let went = await model.makePage("Garden jobs")
        XCTAssertTrue(went)
        await until("made") { model.pages.floating.count == 2 }
        XCTAssertEqual(model.pages.floating.first?.title, "Garden jobs")
    }

    func testAPageThatWasStoppedInTheDemoIsNotMade() async throws {
        let demo: any HeronLink = DemoLink()
        let before = try await demo.pages().count
        let session = try await demo.send(Outgoing(PageWish.make("Garden jobs")))
        try await demo.stop(session)
        // A new message is no leave for the old one to go on.
        _ = try await demo.send(Outgoing("Something else", session: session))
        try await Task.sleep(for: .seconds(2.5))
        let after = try await demo.pages().count
        XCTAssertEqual(after, before)
    }

    // MARK: What goes over the line

    func testAPageReadsWhatTheComputerSends() throws {
        let json = #"{"artifact":{"id":3,"kind":"tracker","title":"Trip","preview":"p","version":4,"outside":true,"secret":false,"owner_edited":false,"pinned":true,"session_id":"s","session_title":null,"agent":"Heron","task_id":null,"created_at":1795003200,"updated_at":1795003200,"ticks":{"done":1,"of":2}},"shown_version":4,"shown_title":"Trip","content":"{}","links":[],"versions":[]}"#
        let read = try Wire.decode(PageReading.self, Data(json.utf8))
        XCTAssertEqual(read.artifact.shape, .tracker)
        XCTAssertEqual(read.artifact.sessionId, "s")
        XCTAssertEqual(read.artifact.ticks, LittlePage.Ticks(done: 1, of: 2))
        XCTAssertEqual(try Wire.decode(LittlePage.self, Data(#"{"id":3,"kind":"song","title":"","preview":"","version":1,"outside":false,"secret":false,"pinned":false,"session_id":"","created_at":0,"updated_at":0}"#.utf8)).shape, .other)
    }

    func testOnlyTheWishIsShownOfAnAsk() {
        XCTAssertEqual(PageWish.short(PageWish.make("a trip")), "a trip")
        // As the computer names a conversation.
        XCTAssertEqual(PageWish.short("Make me a little page: a trip Make it one artifact that I ca…"), "a trip")
        XCTAssertEqual(PageWish.short("Make me a little page: a packing list for a long weekend in…"), "a packing list for a long weekend in…")
        XCTAssertEqual(PageWish.short("Change artifact #4: add milk and bread Keep what I ticked an…"), "Change a page: add milk and bread")
        XCTAssertEqual(PageWish.short(PageWish.change(4, "add milk: two")), "Change a page: add milk: two")
        XCTAssertEqual(PageWish.short(PageWish.keepUp(4, .mondays)), "Keep a page up to date")
        XCTAssertEqual(PageWish.short("Plan my week\nand the next"), "Plan my week\nand the next")
    }

    func testAPagesTitleNeverGetsIntoTheOwnersWords() {
        XCTAssertEqual(PageWish.make("a trip").prefix(29), "Make me a little page: a trip")
        XCTAssertTrue(PageWish.change(4, "add milk").hasPrefix("Change artifact #4: add milk"))
        XCTAssertTrue(PageWish.keepUp(4, .mondays).contains("artifact #4") && PageWish.keepUp(4, .mondays).contains("Every Monday at 8"))
    }

    func testOnlyTheSharedFileMakesAWebView() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 30)
        XCTAssertEqual(try files.filter { try String(contentsOf: $0, encoding: .utf8).contains("WKWebView") }.map(\.lastPathComponent), ["ArtifactPage.swift"])
    }
}
