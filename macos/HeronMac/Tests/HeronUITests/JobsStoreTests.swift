import XCTest
import HeronCore
@testable import HeronUI

@MainActor
final class JobsStoreTests: XCTestCase {
    /// Answers as the core does, and keeps what it was asked.
    private final class FakeCore: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [SharedRequest] = []
        private var takesMore = false
        private var takenName = false
        private var failsToAdd = false

        var requests: [SharedRequest] { lock.withLock { seen } }
        func takeMoreOut() { lock.withLock { takesMore = true } }
        func failToAdd(_ on: Bool) { lock.withLock { failsToAdd = on } }
        func refuseTheName() { lock.withLock { takenName = true } }

        static let job = #"{"name":"Pay the bill","about":"","steps":[{"text":"Find [[bill]]","how":"files","asks":false}],"inputs":[{"name":"bill","value":"","changes":true}],"rules":""}"#
        static let bot = #"{"name":"Mango","title":"","personality":"","expertise":["roses","tulips"],"instructions":"","look":{},"voice":null,"jobs":[]}"#

        func answer(_ request: SharedRequest) throws -> Data {
            try lock.withLock {
                seen.append(request)
                let aJob = #"{"heron":"job","format":1,"job":\#(Self.job)}"#, aBot = #"{"heron":"bot","format":1,"bot":\#(Self.bot)}"#
                switch request {
                case .list, .remove:
                    let files = request == .list ? #"{"key":"file:1","job":\#(Self.job),"at":1,"bot":null}"# : ""
                    return Data(#"{"ready":[{"key":"ready:a","job":\#(Self.job)}],"files":[\#(files)],"shown":[]}"#.utf8)
                case .modelReview, .setModelPolicy: throw CoreError.failed("Missing privacy response.")
                case .run, .policyRun: return Data(#"{"session_id":"s1","run_id":"r","said":"Do it"}"#.utf8)
                case .draftJob: return Data(#"{"file":\#(aJob),"removed":[{"what":"email address","count":2}],"look_at":["Jansen"]}"#.utf8)
                case .draftBot: return Data(#"{"file":\#(aBot),"removed":[],"look_at":[]}"#.utf8)
                case let .pack(thing):
                    let changed = takesMore
                    takesMore = false
                    return Data(#"{"name":"x.heron","text":"{}","file":\#(thing.isBot ? aBot : aJob),"removed":[],"changed":\#(changed)}"#.utf8)
                case .read: return Data(#"{"file":\#(aBot),"check":"c1","addresses":[],"hidden":0}"#.utf8)
                case let .add(_, _, name):
                    if failsToAdd { throw CoreError.failed("Heron's core did not answer.") }
                    if takenName, name == nil { throw CoreError.nameTaken("You already have a bot with that name.") }
                    return Data(#"{"bot":{"name":"Mango"}}"#.utf8)
                }
            }
        }
    }

    private func makeStore() -> (JobsStore, FakeCore) {
        let core = FakeCore(), client = PreviewCoreClient()
        client.interceptShared { try core.answer($0) }
        return (JobsStore(client: client), core)
    }

    func testRestrictedJobAttachesThePolicyToTheRun() async {
        let (store, core) = makeStore()
        await store.load()
        let id = await store.run(store.all[1], values: ["bill": "May"], policy: .zeroRetention)
        XCTAssertEqual(id, "s1")
        XCTAssertEqual(core.requests.last, .policyRun(key: "ready:a", values: ["bill": "May"], policy: .zeroRetention))
    }

    func test_aJobStartsInItsOwnConversation() async {
        let (store, core) = makeStore()
        await store.load()
        XCTAssertEqual(store.all.map(\.key), ["file:1", "ready:a"])
        let session = await store.run(store.all[1], values: ["bill": "May"])
        XCTAssertEqual(session, "s1")
        XCTAssertEqual(core.requests.last, .run(key: "ready:a", values: ["bill": "May"]))
        await store.remove(store.all[1])
        XCTAssertEqual(core.requests.count, 2, "only a job from a file can be removed")
        await store.remove(store.all[0])
        XCTAssertEqual(core.requests.last, .remove(id: "1"))
        XCTAssertEqual(store.jobs?.files, [])
    }

    func test_whatIsSavedWasSeen() async {
        let (store, core) = makeStore()
        await store.load()
        await store.share(store.all[1])
        XCTAssertEqual(store.outgoing?.lookAt, ["Jansen"])
        XCTAssertEqual(store.outgoing.flatMap { JobsStore.removedLine($0.removed) }, "Taken out: 2 email addresses.")
        store.outgoing?.thing.job?.steps[0].text = "Call Jansen"
        core.takeMoreOut()
        let first = await store.pack()
        XCTAssertNil(first, "more was taken out, so it is shown again")
        XCTAssertEqual(store.outgoing?.again, true)
        guard case let .pack(sent)? = core.requests.last else { return XCTFail("it was packed") }
        XCTAssertEqual(sent.job?.steps[0].text, "Call Jansen")
        let second = await store.pack()
        XCTAssertEqual(second?.name, "x.heron")
        XCTAssertNotNil(store.outgoing, "it stays until the file is on disk")
        store.saved(as: "x.heron")
        XCTAssertNil(store.outgoing)
        XCTAssertNotNil(store.note)
    }

    func test_aBotTakesTheJobsTheOwnerChose() async {
        let (store, core) = makeStore()
        await store.load()
        await store.share(bot: "mango")
        XCTAssertEqual(store.outgoing?.expertise, "roses, tulips")
        await store.toggle(store.all[0])
        XCTAssertEqual(core.requests.last, .draftBot(id: "mango", jobs: ["file:1"]))
        await store.toggle(store.all[0])
        XCTAssertEqual(core.requests.last, .draftBot(id: "mango", jobs: []))
        store.outgoing?.expertise = "roses, , bees "
        _ = await store.pack()
        guard case let .pack(sent)? = core.requests.last else { return XCTFail("it was packed") }
        XCTAssertEqual(sent.bot?.expertise, ["roses", "bees"])
    }

    func test_nothingIsKeptUntilTheOwnerAddsItAndATakenNameCanBeChanged() async throws {
        let (store, core) = makeStore()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).heron")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("{}".utf8).write(to: url)
        await store.open(url)
        XCTAssertEqual(store.incoming?.arrival.file.name, "Mango")
        XCTAssertEqual(core.requests, [.read(text: "{}")])
        core.failToAdd(true)
        let unreachable = await store.add()
        XCTAssertFalse(unreachable)
        XCTAssertEqual(store.incoming?.needsName, false, "another name does not help when the core does not answer")
        core.failToAdd(false)
        core.refuseTheName()
        let first = await store.add()
        XCTAssertFalse(first)
        XCTAssertEqual(store.incoming?.needsName, true)
        store.incoming?.newName = " Papaya "
        let second = await store.add()
        XCTAssertTrue(second)
        XCTAssertTrue(core.requests.contains(.add(text: "{}", check: "c1", name: "Papaya")))
        XCTAssertNil(store.incoming)
        XCTAssertTrue(store.note?.contains("Papaya") ?? false)
    }

    func test_aFileThatIsTooBigIsNotRead() async throws {
        let (store, core) = makeStore()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).heron")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(count: JobsStore.maxFile + 1).write(to: url)
        await store.open(url)
        XCTAssertNotNil(store.error)
        XCTAssertTrue(core.requests.isEmpty)
    }

    func test_aStepSaysWhoDoesIt() {
        XCTAssertNil(JobsStore.stepNote(ShownStep(text: "", how: .files)))
        XCTAssertEqual(JobsStore.stepNote(ShownStep(text: "", how: .connected, asks: true)), "in a connected app, asks you first")
        XCTAssertEqual(JobsStore.stepNote(ShownStep(text: "", how: .you, asks: true)), "you do this")
    }

    func test_thePageIsInTheSidebarWithoutAShortcut() {
        XCTAssertTrue(Destination.behindTheScenes.contains(.jobs))
        XCTAssertEqual(Destination.jobs.title, "Jobs")
        XCTAssertNil(Destination.jobs.shortcutDigit)
    }
}
