import XCTest
import HeronCore
@testable import HeronUI

@MainActor
final class MyFilesTests: XCTestCase {
    func testAFolderIsAddedFollowedAndRemoved() async throws {
        let client = PreviewCoreClient(), store = MyFilesStore(client: client)
        store.pollInterval = .milliseconds(5)
        await store.watch()
        XCTAssertEqual(store.state?.folders, [])
        await store.add("/")
        XCTAssertNotNil(store.error, "the core's own sentence says why")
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
