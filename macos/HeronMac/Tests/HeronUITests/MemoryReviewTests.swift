import XCTest
import SwiftUI
import HeronCore
@testable import HeronUI
import os

private final class ShownWording: URLProtocol, @unchecked Sendable {
    static let shown = "Maria leads procurement at Northwind"
    static let confirmations = OSAllocatedUnfairLock(initialState: [String]())
    struct Search {
        var uses = 0
        var revisions = [String]()
    }
    static let search = OSAllocatedUnfairLock(initialState: Search())
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        let reply: String
        switch url.path {
        case "/api/memories":
            let row = Self.search.withLock { state in
                let current = state
                if url.query != nil { state.uses += 1 }
                return current
            }
            let id = row.revisions.isEmpty ? 7 : 8
            let wording = row.revisions.last ?? Self.shown
            reply = #"[{"id":\#(id),"kind":"person","content":"\#(wording)","source":"email","confirmed":false,"uses":\#(row.uses),"created_at":1}]"#
        case "/api/memories/7/history", "/api/memories/8/history":
            reply = #"{"history":[]}"#
        case "/api/memories/7/confirm", "/api/memories/7/revise":
            var body = Data()
            if let stream = request.httpBodyStream {
                stream.open()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    if count <= 0 { break }
                    body.append(buffer, count: count)
                }
                stream.close()
            } else if let data = request.httpBody {
                body = data
            }
            let sent = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
            let wording = sent?["content"] as? String ?? ""
            if url.lastPathComponent == "revise" {
                Self.search.withLock { $0.revisions.append(wording) }
                reply = #"{"id":8,"confirmed":false}"#
            } else {
                Self.confirmations.withLock { $0.append(wording) }
                reply = #"{"confirmed":true}"#
            }
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// Memory review (Phase 2): waiting memories come first, Confirm and Forget act through the core, a reworded waiting
/// memory keeps waiting and shows its earlier wording, Confirm all confirms only what is still waiting, and the sheet
/// draws.
@MainActor
final class MemoryReviewTests: XCTestCase {
    private func client() async throws -> PreviewCoreClient {
        let client = PreviewCoreClient()
        for m in try await client.memories(query: nil) { try await client.deleteMemory(id: m.id) }
        _ = try await client.addMemory(content: "Sam prefers morning meetings", kind: "preference", source: "user", confirmed: true)
        _ = try await client.addMemory(content: "Maria leads procurement at Northwind", kind: "person", source: "email", confirmed: false)
        _ = try await client.addMemory(content: "The Q3 review is in Lisbon", kind: "project", source: "documents", confirmed: false)
        return client
    }

    private func retire(_ item: Memory, on model: AppModel, client: PreviewCoreClient) async throws {
        try await client.deleteMemory(id: item.id)
        model.route(try XCTUnwrap(CoreWire.events(jsonLines: #"{"type":"memory_changed","seq":7,"session_id":"","run_id":""}"#).first))
        for _ in 0..<200 {
            if !model.memoryReview.queue.contains(item), !model.memoryReview.isWorking { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(model.memoryReview.queue.contains(item))
    }

    func testRetiringAnEditedCardPreservesTheDraftWithoutReusingItForTheNextMemory() async throws {
        let client = try await client()
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        model.selection = .memory
        let review = model.memoryReview
        review.scope = .everything
        await review.start()
        await review.skip()
        let target = try XCTUnwrap(review.current)
        let next = try XCTUnwrap(review.queue.last)
        review.beginEdit()
        review.draft = "Please move the Q3 review to Porto"
        try await retire(target, on: model, client: client)
        XCTAssertEqual(review.reviewed, 1)
        XCTAssertEqual(review.remaining, 1)
        XCTAssertEqual(review.current, next)
        XCTAssertTrue(review.isEditing)
        await review.saveEdit()
        XCTAssertEqual(review.draft, "Please move the Q3 review to Porto")
        let remaining = try await client.memories(query: nil)
        XCTAssertTrue(remaining.contains(next))
        review.cancelEdit()
        XCTAssertEqual(review.draft, next.content)
    }

    func testRetiringAnotherCardDoesNotInterruptReviewEditing() async throws {
        let client = try await client()
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        model.selection = .memory
        let review = model.memoryReview
        await review.start()
        let target = try XCTUnwrap(review.current)
        let other = try XCTUnwrap(review.queue.last)
        review.beginEdit()
        review.draft = "Maria now leads purchasing"
        try await retire(other, on: model, client: client)
        XCTAssertEqual(review.current, target)
        XCTAssertEqual(review.waitingCount, 1)
        XCTAssertTrue(review.isEditing)
        XCTAssertEqual(review.draft, "Maria now leads purchasing")
        await review.saveEdit()
        XCTAssertEqual(review.current?.content, "Maria now leads purchasing")
        XCTAssertEqual(review.current?.confirmed, false)
    }

    func testAChangedMemoryCannotAcceptAnOlderInlineEdit() async throws {
        let client = try await client()
        let memory = MemoryStore(client: client)
        await memory.load()
        let target = try XCTUnwrap(memory.toCheck.first)
        try await client.confirmMemory(id: target.id, content: target.content)
        await memory.load()
        let saved = await memory.edit(target, content: "An edit made before confirmation")
        XCTAssertFalse(saved)
        XCTAssertNotNil(memory.actionError)
        let current = try await client.memories(query: nil)
        XCTAssertTrue(current.contains { $0.id == target.id && $0.content == target.content && $0.confirmed })
    }

    func testMissingMemoryDuringSaveStillLeavesTheReviewDraftEditable() async throws {
        let client = try await client()
        let review = MemoryReviewStore(client: client)
        await review.start()
        await review.skip()
        let item = try XCTUnwrap(review.current)
        review.beginEdit()
        review.draft = "The Q3 review moved to Porto"
        try await client.deleteMemory(id: item.id)
        await review.saveEdit()
        XCTAssertNil(review.current)
        XCTAssertTrue(review.isEditing)
        XCTAssertEqual(review.draft, "The Q3 review moved to Porto")
        review.cancelEdit()
        XCTAssertFalse(review.isEditing)
        XCTAssertTrue(review.draft.isEmpty)
    }

    func testWaitingMemoriesComeFirstAndConfirmAndForgetActThroughTheCore() async throws {
        let client = try await client()
        let store = MemoryReviewStore(client: client)
        await store.start()
        XCTAssertEqual(store.queue.count, 2, "the Waiting scope holds only unconfirmed memories")
        XCTAssertEqual(store.current?.content, "Maria leads procurement at Northwind")
        await store.confirm()
        XCTAssertEqual(store.current?.content, "The Q3 review is in Lisbon")
        await store.forget()
        XCTAssertTrue(store.isFinished)
        XCTAssertEqual(store.reviewed, 2)
        let left = try await client.memories(query: nil)
        XCTAssertEqual(left.map(\.content).sorted(), ["Maria leads procurement at Northwind", "Sam prefers morning meetings"])
        XCTAssertTrue(left.allSatisfy(\.confirmed))
        XCTAssertEqual(MemoryReviewCopy.finished(reviewed: store.reviewed), "All done. You went through 2 memories.")
    }

    func testRewordingAWaitingMemoryKeepsItWaitingAndShowsTheEarlierWording() async throws {
        let client = try await client()
        let store = MemoryReviewStore(client: client)
        await store.start()
        store.beginEdit()
        store.draft = "  Maria Alvarez leads procurement at Northwind "
        await store.saveEdit()
        XCTAssertNil(store.error)
        XCTAssertFalse(store.isEditing)
        let current = try XCTUnwrap(store.current)
        XCTAssertEqual(current.content, "Maria Alvarez leads procurement at Northwind")
        XCTAssertFalse(current.confirmed, "rewording does not confirm it")
        XCTAssertEqual(current.source, "email")
        XCTAssertEqual(store.history, ["Maria leads procurement at Northwind"])
        let saved = try await client.memories(query: nil)
        XCTAssertFalse(saved.contains { $0.content == "Maria leads procurement at Northwind" }, "only the new wording is current")
    }

    private func wordingClient() -> CoreClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ShownWording.self]
        let session = URLSession(configuration: config)
        addTeardownBlock { session.invalidateAndCancel() }
        ShownWording.confirmations.withLock { $0 = [] }
        ShownWording.search.withLock { $0 = .init() }
        return CoreClient(endpoint: CoreEndpoint(port: 9, token: "test", backgroundOwner: true, version: "test"), session: session)
    }

    func testRepeatedSearchKeepsInlineEditUnlessTheOriginalMemoryChanged() async throws {
        let list = MemoryStore(client: wordingClient())
        list.query = "Maria"
        await list.load()
        let original = try XCTUnwrap(list.toCheck.first)
        await list.load()
        let latest = try XCTUnwrap(list.toCheck.first)
        XCTAssertEqual(latest.uses, original.uses + 1)
        XCTAssertNotEqual(latest, original)

        var otherSource = original
        otherSource.source = "documents"
        var otherDeadline = original
        otherDeadline.validUntil = .distantFuture
        var otherWording = original
        otherWording.content = "Maria leads sales"
        for stale in [otherSource, otherDeadline, otherWording] {
            let saved = await list.edit(stale, content: "An obsolete draft")
            XCTAssertFalse(saved)
        }
        let saved = await list.edit(original, content: "Maria leads purchasing")
        XCTAssertTrue(saved)
        XCTAssertNil(list.actionError)
        XCTAssertEqual(list.toCheck.first?.content, "Maria leads purchasing")
        XCTAssertEqual(ShownWording.search.withLock { $0.revisions }, ["Maria leads purchasing"])
    }

    func testSearchDuringReviewKeepsTheDraftAndSavesAgainstTheRefreshedCard() async throws {
        let client = wordingClient()
        let review = MemoryReviewStore(client: client)
        await review.start()
        let original = try XCTUnwrap(review.current)
        review.beginEdit()
        review.draft = "Maria leads purchasing"
        _ = try await client.memories(query: "Maria")
        await review.refreshIfOpen()
        XCTAssertEqual(review.current?.uses, original.uses + 1)
        XCTAssertFalse(review.draftDetached)
        XCTAssertTrue(review.isEditing)
        XCTAssertEqual(review.draft, "Maria leads purchasing")
        await review.saveEdit()
        XCTAssertFalse(review.isEditing)
        XCTAssertEqual(review.current?.id, 8)
        XCTAssertEqual(review.current?.content, "Maria leads purchasing")
        XCTAssertEqual(review.current?.uses, original.uses + 1)
        XCTAssertEqual(ShownWording.search.withLock { $0.revisions }, ["Maria leads purchasing"])
    }

    func testConfirmSendsTheWordingOnScreenSoALaterChangeNeedsItsOwnConfirmation() async throws {
        let client = wordingClient()
        let review = MemoryReviewStore(client: client)
        await review.start()
        XCTAssertEqual(review.current?.content, ShownWording.shown)
        await review.confirm()
        XCTAssertNil(review.error)
        let list = MemoryStore(client: client)
        await list.load()
        let waiting = try XCTUnwrap(list.toCheck.first)
        await list.confirm(waiting)
        XCTAssertEqual(ShownWording.confirmations.withLock { $0 }, [ShownWording.shown, ShownWording.shown])
    }

    func testTooShortWordingIsRefusedAndChangesNothing() async throws {
        let client = try await client()
        let store = MemoryReviewStore(client: client)
        await store.start()
        store.beginEdit()
        store.draft = "x"
        await store.saveEdit()
        XCTAssertEqual(store.error, "Write at least 3 characters.")
        XCTAssertEqual(store.current?.content, "Maria leads procurement at Northwind")
    }

    func testConfirmationRefreshesTheListWhenItReplacesAnOlderFact() async throws {
        let client = try await client()
        let store = MemoryStore(client: client)
        await store.load()
        let earlier = try XCTUnwrap(store.confirmed.first)
        let waiting = try XCTUnwrap(store.toCheck.first)
        try await client.deleteMemory(id: earlier.id)
        await store.confirm(waiting)
        XCTAssertNil(store.actionError)
        XCTAssertEqual(store.confirmed.map(\.id), [waiting.id])
    }

    func testReviewAdvancesPastRetiredMemoriesWithoutCountingThem() async throws {
        let client = try await client()
        let store = MemoryReviewStore(client: client)
        store.scope = .everything
        await store.start()
        XCTAssertEqual(store.queue.count, 3)
        let kept = try XCTUnwrap(store.queue.last)
        let superseded = try XCTUnwrap(store.queue.dropFirst().first)
        try await client.deleteMemory(id: superseded.id)
        await store.confirm()
        XCTAssertNil(store.error)
        XCTAssertEqual(store.current, kept)
        XCTAssertEqual(store.draft, kept.content)
        XCTAssertEqual(store.reviewed, 1)
        XCTAssertEqual(store.remaining, 1)
        XCTAssertEqual(store.waitingCount, 0)
    }

    func testRetiringEveryRemainingCardFinishesTheReview() async throws {
        let client = try await client()
        let store = MemoryReviewStore(client: client)
        store.scope = .everything
        await store.start()
        for item in store.queue.dropFirst() { try await client.deleteMemory(id: item.id) }
        await store.confirm()
        XCTAssertNil(store.error)
        XCTAssertTrue(store.isFinished)
        XCTAssertEqual(store.reviewed, 1)
        XCTAssertTrue(store.draft.isEmpty)
        XCTAssertTrue(store.history.isEmpty)
    }

    func testRejectedConfirmationKeepsTheCurrentMemoryAndStopsBulkReview() async throws {
        let client = try await client()
        let store = MemoryReviewStore(client: client)
        await store.start()
        let first = try XCTUnwrap(store.current)
        client.failWrites(with: .failed("Refresh before continuing."))
        await store.confirm()
        XCTAssertNotNil(store.error)
        XCTAssertEqual(store.current?.id, first.id)
        await store.confirmAllWaiting()
        XCTAssertTrue(store.current?.confirmed == false)
        XCTAssertEqual(store.reviewed, 0)
        XCTAssertEqual(store.waitingCount, 2)
    }

    func testConfirmAllConfirmsOnlyWhatIsWaitingAndEverythingScopeListsConfirmedToo() async throws {
        let client = try await client()
        let store = MemoryReviewStore(client: client)
        store.scope = .everything
        await store.start()
        XCTAssertEqual(store.queue.count, 3)
        XCTAssertEqual(store.queue.last?.content, "Sam prefers morning meetings", "confirmed memories come after the waiting ones")
        XCTAssertEqual(store.waitingCount, 2)
        await store.confirmAllWaiting()
        XCTAssertTrue(store.isFinished)
        let all = try await client.memories(query: nil)
        XCTAssertTrue(all.allSatisfy(\.confirmed))
    }

    func testReviewNamesTheChosenAssistantAndKeepsOutsideSourcesDistinct() {
        XCTAssertTrue(MemoryReviewCopy.intro(agentName: "Pip").hasPrefix("Pip uses confirmed memories"))
        var memory = Memory(id: 1, kind: "fact", content: "I like tea", source: "user", confirmed: true, uses: 0, createdAt: .now)
        XCTAssertEqual(MemoryReviewCopy.source(memory, agentName: "Pip"), "You told Pip")
        for source in ["auto", "agent"] {
            memory.source = source
            XCTAssertEqual(MemoryReviewCopy.source(memory, agentName: "Pip"), "Pip noticed")
        }
        memory.source = "email"
        XCTAssertEqual(MemoryReviewCopy.source(memory, agentName: "Pip"), "From email")
    }

    func testConfirmAllSaysHowManyCameFromOutsideSources() async throws {
        let client = try await client()
        _ = try await client.addMemory(content: "Sam likes tea", kind: "preference", source: "auto", confirmed: false)
        _ = try await client.addMemory(content: "Invoices go out on Friday", kind: "fact", source: "google_email:work", confirmed: false)
        let store = MemoryReviewStore(client: client)
        await store.start()
        XCTAssertEqual(store.waitingCount, 4)
        XCTAssertEqual(store.waitingOutsideCount, 3, "email, documents and an account's mail are outside; Heron's own `auto` is not")
        XCTAssertEqual(MemoryReviewCopy.confirmAllLabel(waiting: 4, outside: 3), "Confirm all 4 waiting (3 from outside sources)…")
        XCTAssertEqual(MemoryReviewCopy.confirmAllLabel(waiting: 3, outside: 1), "Confirm all 3 waiting (1 from an outside source)…")
        XCTAssertEqual(MemoryReviewCopy.confirmAllLabel(waiting: 2, outside: 0), "Confirm all 2 waiting…")
        let warning = "Pip will use each of them in every conversation. You can still edit or forget any of them later."
        let outside = MemoryReviewCopy.confirmAllMessage(outside: 3, agentName: "Pip")
        XCTAssertTrue(outside.contains("3 of them came from outside sources"))
        XCTAssertTrue(outside.hasSuffix(warning))
        XCTAssertEqual(MemoryReviewCopy.confirmAllMessage(outside: 0, agentName: "Pip"), warning)
        // Skipping one moves it out of what Confirm all would confirm, and out of the count.
        XCTAssertEqual(store.current?.source, "email", "the fixture order puts the oldest waiting memory first")
        await store.skip()
        XCTAssertEqual(store.waitingCount, 3)
        XCTAssertEqual(store.waitingOutsideCount, 2)
    }

    func testMemoryStoreEditGoesThroughReviseAndKeepsStanding() async throws {
        let client = try await client()
        let memory = MemoryStore(client: client)
        await memory.load()
        let waiting = try XCTUnwrap(memory.toCheck.first { $0.source == "email" })
        await memory.edit(waiting, content: "Maria Alvarez leads procurement")
        XCTAssertNil(memory.actionError)
        let edited = try XCTUnwrap(memory.memories.first { $0.content == "Maria Alvarez leads procurement" })
        XCTAssertFalse(edited.confirmed)
        let history = try await client.memoryHistory(id: edited.id)
        XCTAssertEqual(history, ["Maria leads procurement at Northwind"])
    }

    // MARK: Snapshot

    func testReviewSheetLight() async throws {
        let client = try await client()
        let store = MemoryReviewStore(client: client)
        await store.start()
        try snapshotOnceRecorded(MemoryReviewView(store: store, agentName: "Heron", onDone: {}), name: "memory-review-light", size: CGSize(width: 560, height: 0), dark: false)
    }

    func testReviewSheetDark() async throws {
        let client = try await client()
        let store = MemoryReviewStore(client: client)
        await store.start()
        try snapshotOnceRecorded(MemoryReviewView(store: store, agentName: "Heron", onDone: {}), name: "memory-review-dark", size: CGSize(width: 560, height: 0), dark: true)
    }

    /// The usual record-and-fail-once snapshot once a reference exists for any macOS. Until the owner records one
    /// (`HERON_RECORD_SNAPSHOTS=1 swift test` on their Mac, then review the PNGs), the view must still render, and the
    /// comparison is skipped, so CI on another macOS major doesn't record a picture nobody reviewed.
    private func snapshotOnceRecorded<V: View>(_ view: V, name: String, size: CGSize, dark: Bool) throws {
        let recorded = (try? FileManager.default.contentsOfDirectory(atPath: Snapshot.directory.path))?
            .contains { $0.hasPrefix("\(name).macos") && $0.hasSuffix(".png") } ?? false
        if recorded || ProcessInfo.processInfo.environment["HERON_RECORD_SNAPSHOTS"] != nil {
            try assertSnapshot(view, name: name, size: size, dark: dark)
            return
        }
        let theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: dark)
        let themed = view.environment(\.colorScheme, dark ? .dark : .light).environment(\.heronTheme, theme)
            .environment(\.heronSnapshotMode, true).environment(\.heronFlatScroll, true)
            .frame(width: size.width, alignment: .topLeading).background(theme.window)
        let image = try Snapshot.render(themed, width: size.width, height: size.height)
        XCTAssertGreaterThan(image.width, 0)
        XCTAssertGreaterThan(image.height, 0)
        throw XCTSkip("No reference for \(name) yet: record it on the owner's Mac with HERON_RECORD_SNAPSHOTS=1.")
    }
}
