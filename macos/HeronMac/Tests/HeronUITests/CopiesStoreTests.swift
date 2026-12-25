import XCTest
import SwiftUI
import HeronCore
@testable import HeronUI

/// A stand-in for the core's copies: one project, and what was asked of it.
private final class Desk: @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [CopyRequest] = []
    private var held: [String] = []
    private var refusal: CopyRefusal?
    private var conflicts: [String] = []

    var requests: [CopyRequest] { lock.withLock { asked.filter { if case .changes = $0 { false } else { $0 != .list } } } }
    func seed(_ id: String) { lock.withLock { held.append(id) } }
    func refuse(_ why: CopyRefusal?) { lock.withLock { refusal = why } }
    func conflict(in files: [String]) { lock.withLock { conflicts = files } }

    private func copy(_ id: String) -> String {
        let marks = conflicts.map { "\"\($0)\"" }.joined(separator: ",")
        return #"{"session_id":"\#(id)","title":"Add a dark mode","project":"/Users/sam/shop","path":"/Users/sam/HeronCopies/shop","branch":"heron/add-a-dark-mode","from_branch":"main","conflicts":[\#(marks)],"created_at":1795003200,"doing":"idle","uncommitted":1}"#
    }

    func answer(_ request: CopyRequest) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        asked.append(request)
        let text: String
        switch request {
        case .list: text = #"{"copies":[\#(held.map(copy).joined(separator: ","))]}"#
        case .changes:
            text = #"{"tree":"t1","files":[{"path":"style.css","status":"changed","added":2,"removed":1,"lines":["@@ -1 +1,2 @@","-body { color: black }","+body { color: var(--ink) }","+:root { --ink: black }"],"truncated":false}],"unsaved":true,"behind":1,"skipped":[]}"#
        case .branches: text = #"{"branches":["main","dev"]}"#
        case .start: held.append("new-1"); text = copy("new-1")
        default:
            if let refusal { throw refusal }
            switch request {
            case .bringIn: text = #"{"branch":"main"}"#
            case .update:
                conflicts = ["style.css"]
                text = #"{"conflicts":["style.css"]}"#
            case .publish: text = #"{"branch":"heron/add-a-dark-mode","url":"https://github.com/o/shop/pull/7","note":null}"#
            case .discard(let id, _): held.removeAll { $0 == id }; text = #"{"kept":"abc"}"#
            default: text = #"{"commit":"abc"}"#
            }
        }
        return Data(text.utf8)
    }
}

@MainActor
final class CopiesStoreTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_795_003_200)

    private func make(_ copies: String...) -> (PreviewCoreClient, Desk) {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: now)
        let desk = Desk()
        copies.forEach(desk.seed)
        client.interceptCopies { try desk.answer($0) }
        return (client, desk)
    }

    private func looking() async -> (CopiesStore, Desk) {
        let (client, desk) = make("s")
        let store = CopiesStore(client: client)
        await store.load()
        await store.look(at: "s")
        return (store, desk)
    }

    override func tearDown() {
        TestDefaults.removeAll()
        super.tearDown()
    }

    func test_aFirstMessageStartsInItsOwnCopyOnlyWhenAsked() async throws {
        let (client, desk) = make()
        try await client.acceptRiskNotice(version: 3)
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        model.chat.composer = "Hello"
        await model.chat.send()
        XCTAssertEqual(desk.requests, [])

        model.chat.startNewConversation()
        model.copies.startsInCopy = true
        model.copies.folder = URL(fileURLWithPath: "/Users/sam/shop")
        await model.chat.send("Prep my day.")
        XCTAssertEqual(desk.requests, [], "a prompt the app sends is not about the project")

        model.chat.startNewConversation()
        model.chat.composer = "Add a dark mode"
        await model.chat.send()
        XCTAssertEqual(desk.requests, [.start(folder: "/Users/sam/shop", name: "Add a dark mode")])
        XCTAssertEqual(model.chat.currentSessionID, "new-1")
        XCTAssertFalse(model.copies.startsInCopy, "the next conversation is an ordinary one again")
        XCTAssertEqual(model.copies.done, "1 file in the project was not committed, so it is not in this copy.")
    }

    func test_aCopyThatCannotBeMadeKeepsTheMessage() async {
        let (client, _) = make()
        client.interceptCopies { request in
            if case .start = request { throw CopyRefusal(reason: .refused, message: "That folder is not in a git project.") }
            return Data(#"{"copies":[]}"#.utf8)
        }
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        model.copies.startsInCopy = true
        model.chat.composer = "Add a dark mode"
        await model.chat.send()
        XCTAssertEqual(model.chat.composerError?.title, "That folder is not in a git project.")
        XCTAssertEqual(model.chat.composer, "Add a dark mode")
        XCTAssertNil(model.chat.currentSessionID, "it did not go on in the project instead")
    }

    func test_everyActionIsAboutTheChangesOnTheScreen() async {
        let (store, desk) = await looking()
        XCTAssertEqual(store.message, "Add a dark mode")
        XCTAssertEqual(store.changes.map(CopiesStore.count), "1 file changed, +2 −1")
        await store.bringIn()
        XCTAssertEqual(store.done, "The project has these changes now, on main.")
        await store.publish()
        XCTAssertEqual(store.pullRequest?.absoluteString, "https://github.com/o/shop/pull/7")
        XCTAssertEqual(desk.requests, [.bringIn(id: "s", tree: "t1", message: "Add a dark mode"),
                                       .save(id: "s", tree: "t1", message: "Add a dark mode"),
                                       .publish(id: "s", tree: "t1", title: "Add a dark mode")])
        store.message = " "
        XCTAssertFalse(store.canBringIn || store.canSave || store.canPublish, "changes are kept with words")
    }

    func test_aCopyStartsFromTheChosenBranchOnce() async throws {
        let (client, desk) = make()
        let store = CopiesStore(client: client)
        store.startsInCopy = true
        store.folder = URL(fileURLWithPath: "/Users/sam/shop")
        store.branch = "dev"
        _ = try await store.startIfAsked(for: "Go on")
        XCTAssertEqual(desk.requests, [.start(folder: "/Users/sam/shop", name: "Go on", branch: "dev")])
        XCTAssertNil(store.branch)
        store.branch = "dev"
        store.folder = nil
        XCTAssertNil(store.branch, "another project has other branches")
    }

    func test_theOwnerSaysHowFarHeronGoesWithThePullRequest() async {
        let (store, desk) = await looking()
        await store.lookAfter(PullRequestCare(on: true, push: true))
        XCTAssertEqual(desk.requests, [.lookAfter(id: "s", PullRequestCare(on: true, push: true))])
        XCTAssertNil(store.work)
    }

    func test_aRefusalIsShownAndTheChangesAreReadAgain() async {
        let (store, desk) = await looking()
        desk.refuse(CopyRefusal(reason: .changed, message: "The copy changed after you looked at it."))
        await store.bringIn()
        XCTAssertEqual(store.error, "The copy changed after you looked at it.")
        XCTAssertNil(store.done)
        XCTAssertNotNil(store.changes)
        XCTAssertNil(store.work)
    }

    func test_anUpdateThatMeetsChangesToTheSameLinesAsksForThemToBeSettled() async {
        let (store, _) = await looking()
        await store.update()
        XCTAssertEqual(store.conflicts, ["style.css"])
        XCTAssertNil(store.done)
        XCTAssertFalse(store.canBringIn || store.canPublish)
        XCTAssertTrue(CopiesStore.settleRequest(store.conflicts).contains("style.css"))
    }

    func test_aCopyThrownAwayLeavesTheList() async {
        let (store, desk) = await looking()
        desk.refuse(CopyRefusal(reason: .refused, message: "No."))
        let refused = await store.discard("s")
        XCTAssertFalse(refused)
        XCTAssertEqual(store.copies.count, 1)
        desk.refuse(nil)
        let gone = await store.discard("s")
        XCTAssertTrue(gone)
        XCTAssertTrue(store.copies.isEmpty)
        XCTAssertNil(store.changes)
    }

    /// PNGs for a reviewer, when `HERON_PROOF_DIR` names a folder.
    func test_renderTheScreens() async throws {
        guard let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty else { throw XCTSkip("HERON_PROOF_DIR is not set") }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let (client, _) = make("s")
        client.seedSession(id: "s", title: "Add a dark mode", origin: "user", messages: 2)
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            model.chat.startNewConversation()
            model.copies.startsInCopy = true
            try write(ChatView(model: model), "copies-1-new-\(mode)", CGSize(width: 900, height: 640), dark, dir)
            model.copies.startsInCopy = false
            await model.chat.open(id: "s")
            await model.copies.load()
            await model.copies.look(at: "s")
            try write(ChatView(model: model), "copies-2-chat-\(mode)", CGSize(width: 900, height: 640), dark, dir)
            try write(CopyReviewView(model: model), "copies-3-review-\(mode)", CGSize(width: 820, height: 640), dark, dir)
            try write(CopiesView(model: model), "copies-4-list-\(mode)", CGSize(width: 560, height: 300), dark, dir)
        }
    }

    private func write<V: View>(_ view: V, _ name: String, _ size: CGSize, _ dark: Bool, _ dir: URL) throws {
        let theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: dark)
        let content = view
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.heronTheme, theme)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .background(theme.window)
        let rep = NSBitmapImageRep(cgImage: try Snapshot.renderHosted(content, size: size, dark: dark))
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(name).png"))
    }
}
