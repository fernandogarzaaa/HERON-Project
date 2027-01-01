import XCTest
@testable import HeronCore

final class MyFilesWireTests: XCTestCase {
    private let source = #"{"number":1,"mark":3,"name":"Home/Lease.pdf","place":"page 3","heading":"","quote":"The deposit is 1,800 euros.","path":"/Users/sam/Papers/Home/Lease.pdf"}"#

    func testFoldersAreRead() throws {
        let json = #"{"folders":[{"path":"/Users/sam/Papers","name":"Papers","files":4,"left_out":1,"found":true}],"files":4,"left_out":1,"left_out_files":[{"folder":"/Users/sam/Papers","name":"passwords.txt","why":"Its name says it holds passwords or keys"}],"reading":{"done":3,"total":9},"model":"claude-sonnet","model_is_local":false}"#
        let page = try CoreWire.decode(FileFolders.self, Data(json.utf8))
        XCTAssertEqual(page.folders, [FileFolder(path: "/Users/sam/Papers", name: "Papers", files: 4, leftOut: 1)])
        XCTAssertEqual(page.leftOutFiles.map(\.name), ["passwords.txt"])
        XCTAssertEqual(page.reading, ReadingProgress(done: 3, total: 9))
    }

    func testPartialFolderScanKeepsTheIndexedCount() throws {
        let json = #"{"path":"/Papers","name":"Papers","files":23,"left_out":2,"found":true,"incomplete":true}"#
        let folder = try CoreWire.decode(FileFolder.self, Data(json.utf8))
        XCTAssertEqual(folder, FileFolder(path: "/Papers", name: "Papers", files: 23, leftOut: 2, incomplete: true))
    }

    func testFolderCardReportsCoverageAndPointsToLiveProgress() throws {
        func summary(_ scan: String, _ count: String = "23", connected: Bool = true) throws -> String {
            let data = #"{"documents":{"connected":\#(connected),"folders":["/Papers"],"indexed":\#(count),"left_out":2,"scan":"\#(scan)"}}"#
            return try XCTUnwrap(CoreWire.connections(Data(data.utf8)).first).detail
        }
        let partial = try summary("incomplete")
        XCTAssertTrue(partial.contains("23 files indexed, 2 left out"))
        XCTAssertTrue(partial.contains("Incomplete scan"))
        XCTAssertTrue(partial.contains("Folders and files"))
        let active = try summary("reading")
        XCTAssertTrue(active.contains("Scan in progress"))
        XCTAssertTrue(active.contains("Folders and files"))
        XCTAssertFalse(active.contains("Incomplete scan"))
        let missing = try summary("unavailable", "null")
        XCTAssertTrue(missing.contains("File count unavailable"))
        XCTAssertFalse(missing.contains("0 files"))
        XCTAssertEqual(try summary("complete", connected: false), "Not connected")
    }

    func testAReplyBringsItsSources() throws {
        let sources = FileSource.list(try JSONSerialization.jsonObject(with: Data("[\(source)]".utf8)))
        XCTAssertEqual(sources.map(\.label), ["Lease.pdf, page 3"])
        XCTAssertEqual(sources.first?.mark, 3)
        XCTAssertEqual(FileSource.list(nil), [])
        XCTAssertEqual(FileSource(number: 1, mark: 1, name: "a/Lease.docx", heading: "Deposit", quote: "", path: "").label, "Lease.docx, “Deposit”")
    }

    /// Two parts of one reply each count their sources from 1. Shown as one message, they go on counting.
    func testPartsOfAReplyKeepTheirSourcesApart() throws {
        let json = #"{"id":"s","title":"t","busy":false,"interrupted":false,"messages":[{"role":"user","content":"Rent?"},{"role":"assistant","content":"The deposit [1].","tool_calls":[{"id":"c","function":{"name":"read_my_file","arguments":"{}"}}],"sources":[\#(source)]},{"role":"tool","tool_call_id":"c","content":"ok"},{"role":"assistant","content":"The rent [1].","sources":[\#(source)]}]}"#
        let reply = try XCTUnwrap(try CoreWire.session(Data(json.utf8)).messages.last)
        XCTAssertEqual(reply.content, "The deposit [1].\n\nThe rent [2].")
        XCTAssertEqual(reply.sources.map(\.number), [1, 2])
    }

    func testMarksAreLeftOutWhileAReplyIsWritten() {
        XCTAssertEqual(FileMarks.removed(from: "It is due [f3], as agreed [f3, f12]."), "It is due, as agreed.")
        for half in [" [", " [f", " [f1", " [f1, f"] {
            XCTAssertEqual(FileMarks.removed(from: "It is due" + half, live: true), "It is due", half)
        }
        XCTAssertEqual(FileMarks.removed(from: "See [this](https://example.com) and a[0]", live: true), "See [this](https://example.com) and a[0]")
    }
}
