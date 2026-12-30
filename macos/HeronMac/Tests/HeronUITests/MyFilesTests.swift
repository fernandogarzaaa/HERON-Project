import XCTest
import os
import HeronCore
@testable import HeronUI

private final class FolderPoll: URLProtocol, @unchecked Sendable {
    struct Pending {
        var started: XCTestExpectation?
        var request: FolderPoll?
    }

    static let pending = OSAllocatedUnfairLock(initialState: Pending())
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        if request.url?.path == "/api/files", request.httpMethod == "GET" {
            Self.pending.withLock {
                $0.request = self
                $0.started?.fulfill()
            }
        } else {
            XCTAssertEqual(request.url?.path, "/api/files/folders/remove")
            XCTAssertEqual(request.httpMethod, "POST")
            reply(folders: [])
        }
    }

    func reply(folders: [FileFolder]) {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        do {
            let data = try encoder.encode(FileFolders(folders: folders, model: "local"))
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
}

@MainActor
final class MyFilesTests: XCTestCase {
    func testALatePollCannotRestoreARemovedFolder() async throws {
        let started = expectation(description: "Folder poll started")
        FolderPoll.pending.withLock { $0 = FolderPoll.Pending(started: started) }
        defer { FolderPoll.pending.withLock { $0 = .init() } }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FolderPoll.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let endpoint = CoreEndpoint(port: 9, token: "fixture", backgroundOwner: true, version: "test")
        let store = MyFilesStore(client: CoreClient(endpoint: endpoint, session: session))
        let folder = FileFolder(path: "/Papers", name: "Papers", files: 17)
        let poll = Task { await store.watch() }
        let result = await XCTWaiter.fulfillment(of: [started], timeout: 3)
        XCTAssertEqual(result, .completed)
        let request = try XCTUnwrap(FolderPoll.pending.withLock { $0.request })
        await store.remove(folder)
        XCTAssertEqual(store.state?.folders, [])
        request.reply(folders: [folder])
        await poll.value
        XCTAssertEqual(store.state?.folders, [])
        XCTAssertNil(store.error)
    }

    func testAFolderIsAddedFollowedAndRemoved() async throws {
        let client = PreviewCoreClient(), store = MyFilesStore(client: client)
        store.pollInterval = .milliseconds(5)
        await store.watch()
        XCTAssertEqual(store.state?.folders, [])
        await store.add("/")
        XCTAssertNotNil(store.error, "the core's own sentence says why")
        let refusal = store.error
        await store.watch()
        XCTAssertEqual(store.error, refusal)
        await store.add("/Users/sam/Papers")
        XCTAssertNil(store.error)
        XCTAssertNotNil(store.state?.reading)
        await store.watch()
        XCTAssertNil(store.state?.reading, "it keeps asking until the reading is done")
        let folder = try XCTUnwrap(store.state?.folders.first)
        XCTAssertEqual(MyFilesStore.count(of: folder), "12 files ready, 1 left out")
        await store.remove(folder)
        XCTAssertEqual(store.state?.folders, [])
        XCTAssertEqual(client.filesRequests.last, .remove(path: "/Users/sam/Papers"))
    }

    func testPartialFolderScansAndProgressDoNotClaimFullCoverage() {
        var folder = FileFolder(path: "/Papers", name: "Papers", files: 23, leftOut: 2, incomplete: true)
        let count = MyFilesStore.count(of: folder)
        XCTAssertTrue(count.contains("Incomplete scan"))
        XCTAssertTrue(count.contains("23 files indexed"))
        XCTAssertTrue(count.contains("2 left out"))
        XCTAssertTrue(count.contains("Look for changes"))
        folder.found = false
        XCTAssertTrue(MyFilesStore.count(of: folder).contains("disk"))
        XCTAssertEqual(MyFilesStore.reading(ReadingProgress(done: 12, total: 0)), "Checked 12 files so far.")
        XCTAssertTrue(MyFilesStore.reading(ReadingProgress(done: 12, total: 15)).contains("12 of 15"))
    }

    func testThePrivacyLineSaysWhereThePassagesGo() {
        XCTAssertTrue(MyFilesStore.privacy(FileFolders(folders: [], model: "claude-sonnet")).contains("go to your AI model (claude-sonnet)"))
        XCTAssertTrue(MyFilesStore.privacy(FileFolders(folders: [], model: "llama", modelIsLocal: true)).contains("stay here"))
        XCTAssertTrue(SourceCopy.documentsSentence.contains("go to your AI model"))
    }

    func testAFinishedReplyTurnsMarksIntoSources() {
        var message = ChatMessage(id: "a", role: .assistant, text: "The deposit is 1,800 euros [f1", steps: [], finished: false, error: nil)
        XCTAssertEqual(message.shownText, "The deposit is 1,800 euros")
        message.text = "The deposit is 1,800 euros [1]."
        message.finished = true
        XCTAssertEqual(message.shownText, "The deposit is 1,800 euros [1].")
    }

    func testSourcesAreNotReadAloud() {
        XCTAssertEqual(SpokenText.plain("The deposit is 1,800 euros [f1]. It comes back [2, 3]."), "The deposit is 1,800 euros. It comes back.")
        XCTAssertEqual(SpokenText.plain("See [1](https://example.com/a)."), "See 1.")
    }
}
