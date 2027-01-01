import XCTest
import SwiftUI
import WebKit
import Network
@testable import HeronCore
@testable import HeronUI

private actor Kept {
    private(set) var requests: [ArtifactRequest] = []
    var version = 1
    var content: String
    init(_ content: String) { self.content = content }

    func answer(_ request: ArtifactRequest) throws -> Data {
        requests.append(request)
        switch request {
        case .all: return Data(#"{"artifacts":[\#(row)]}"#.utf8)
        case .show(_, let asked):
            let text = String(data: try JSONEncoder().encode(content), encoding: .utf8)!
            return Data(#"{"artifact":\#(row),"shown_version":\#(asked ?? version),"shown_title":"Repairs","content":\#(text),"links":["https://example.com/a"],"versions":[{"version":1,"by_owner":false,"created_at":1795003200}]}"#.utf8)
        case let .change(_, base, _, text):
            guard base == version else { throw CoreError.artifactChanged }
            version += 1
            if let text { content = text }
            return Data(#"{"version":\#(version)}"#.utf8)
        default: throw CoreError.notFound
        }
    }

    /// A bot changed it.
    func moveOn() { version += 1 }
    var kind = "tracker"
    func set(kind: String) { self.kind = kind }
    private var row: String { ArtifactsTests.row(1, kind: kind, version: version, pinned: true) }
}

@MainActor
final class ArtifactsTests: XCTestCase {
    nonisolated static func row(_ id: Int, kind: String = "document", version: Int = 1, session: String = "s1", task: String = "null", pinned: Bool = false, outside: Bool = false,
                                title: String = "Repairs", preview: String = "Item\\tDone\\nPaint\\t–") -> String {
        #"{"id":\#(id),"kind":"\#(kind)","title":"\#(title)","preview":"\#(preview)","version":\#(version),"outside":\#(outside),"secret":false,"owner_edited":false,"pinned":\#(pinned),"session_id":"\#(session)","session_title":"House","agent":"Nova","task_id":\#(task),"created_at":1795003200,"updated_at":1795003200}"#
    }

    private nonisolated static let table = #"{"columns":[{"name":"Item","type":"text"},{"name":"Done","type":"check"}],"rows":[["Paint","false"]]}"#

    private func makeStore(_ kept: Kept) -> ArtifactsStore {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: Date(timeIntervalSince1970: 1_795_003_200))
        client.interceptArtifacts { try await kept.answer($0) }
        return ArtifactsStore(client: client, settle: .milliseconds(10))
    }

    // MARK: The client

    func test_eachRequestNamesItsRoute() {
        let change = ArtifactRequest.change(3, base: 2, title: nil, content: "x").wire
        XCTAssertEqual(change.method + change.path, "POST/artifacts/3")
        XCTAssertEqual(change.body, .object(["base": .number(2), "content": .string("x")]), "a title that did not change is not sent")
        let export = ArtifactRequest.export(3, format: "pdf", version: 1).wire
        XCTAssertEqual(export.query, [URLQueryItem(name: "format", value: "pdf"), URLQueryItem(name: "version", value: "1")])
        XCTAssertEqual(ArtifactRequest.show(3, version: nil).wire.query, [])
        XCTAssertEqual(ArtifactRequest.delete(3).wire.method, "DELETE")
    }

    func test_cardsAreFoundByConversationTaskKindAndWords() async {
        let client = PreviewCoreClient()
        client.interceptArtifacts { _ in Data(#"{"artifacts":[\#(Self.row(2, kind: "page", task: "7", title: "Week")),\#(Self.row(1, pinned: true)),\#(Self.row(3, kind: "hologram", session: "s2"))]}"#.utf8) }
        let store = ArtifactsStore(client: client)
        await store.load()
        XCTAssertEqual(store.made(in: "s1").map(\.id), [1, 2])
        XCTAssertEqual(store.made(in: nil), [])
        XCTAssertEqual(store.made(for: 7).map(\.title), ["Week"])
        XCTAssertEqual(store.pinned.map(\.id), [1])
        XCTAssertEqual(store.artifacts.last?.kind, .other, "a kind this app does not know is still listed")
        store.search = "week"
        XCTAssertEqual(store.shown.map(\.id), [2])
        store.kind = .document
        XCTAssertEqual(store.shown, [])
    }

    // MARK: Changes

    func test_aTickedBoxIsSavedAndTheNextOneIsSavedOverIt() async throws {
        let kept = Kept(Self.table)
        let store = makeStore(kept)
        await store.open(1)
        store.setCell(row: 0, column: 1, to: "true")
        store.setCell(row: 9, column: 1, to: "true")
        store.addRow()
        await store.close()
        XCTAssertNil(store.opened)
        await store.open(1)
        XCTAssertEqual(store.table?.rows, [["Paint", "true"], ["", "false"]])
        store.removeRow(1)
        store.setCell(row: 0, column: 0, to: "Paint the door")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(store.hasUnsaved, "saved by itself")
        let version = await kept.version
        XCTAssertEqual(store.opened?.shownVersion, version)
    }

    func test_aChangeOverABotsNewerVersionIsKeptOnScreenUntilTheOwnerDropsIt() async {
        let kept = Kept(Self.table)
        let store = makeStore(kept)
        await store.open(1)
        await kept.moveOn()
        store.setCell(row: 0, column: 1, to: "true")
        await store.close()
        XCTAssertNotNil(store.opened, "it stays open with what the owner typed")
        XCTAssertTrue(store.hasConflict)
        XCTAssertEqual(store.table?.rows, [["Paint", "true"]])
        XCTAssertFalse(store.canEdit)
        await store.reload()
        XCTAssertFalse(store.hasConflict)
        XCTAssertEqual(store.table?.rows, [["Paint", "false"]])
    }

    func test_whatABotChangesShowsUnlessTheOwnerIsWriting() async {
        let kept = Kept("One")
        await kept.set(kind: "document")
        let store = makeStore(kept)
        await store.open(1)
        await kept.moveOn()
        await store.refresh()
        XCTAssertEqual(store.opened?.shownVersion, 2)
        store.beginEditing()
        store.draft = "Two"
        await kept.moveOn()
        await store.refresh()
        XCTAssertEqual(store.draft, "Two")
        XCTAssertTrue(store.hasConflict)
        await store.close()
        XCTAssertNotNil(store.opened)
        await store.reload()
        XCTAssertNil(store.draft)
        await store.show(version: 1)
        XCTAssertFalse(store.canEdit, "an old version is only read")
        store.beginEditing()
        XCTAssertNil(store.draft)
    }

    func test_whatIsTypedDuringASaveStaysAsAnUnsavedDraft() async {
        let kept = Kept("One")
        await kept.set(kind: "document")
        let gate = Gate()
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: Date(timeIntervalSince1970: 1_795_003_200))
        client.interceptArtifacts { request in
            if case .change = request { await gate.wait() }
            return try await kept.answer(request)
        }
        let store = ArtifactsStore(client: client)
        await store.open(1)
        store.beginEditing()
        store.draft = "Two"
        let save = Task { await store.saveDocument() }
        await gate.reached()
        store.draft = "Two more"
        await gate.open()
        await save.value
        XCTAssertEqual(store.draft, "Two more")
        XCTAssertEqual(store.opened?.content, "Two")
        XCTAssertTrue(store.hasUnsaved)
        XCTAssertFalse(store.hasConflict)
        await store.saveDocument()
        XCTAssertNil(store.draft, "nothing was typed during this save")
        XCTAssertFalse(store.hasUnsaved)
        let saved = await kept.content
        XCTAssertEqual(saved, "Two more")
    }

    /// The save went through and the read after it failed. The editor is not left on the old version.
    func test_aSaveWhoseReadFailsKeepsItsVersion() async {
        let kept = Kept("One")
        await kept.set(kind: "document")
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: Date(timeIntervalSince1970: 1_795_003_200))
        client.interceptArtifacts { try await kept.answer($0) }
        let store = ArtifactsStore(client: client)
        await store.open(1)
        store.beginEditing()
        store.draft = "Two"
        client.interceptArtifacts { request in
            if case .show = request { throw CoreError.failed("The connection was lost.") }
            return try await kept.answer(request)
        }
        await store.saveDocument()
        client.interceptArtifacts { try await kept.answer($0) }
        store.beginEditing()
        store.draft = "Three"
        await store.saveDocument()
        XCTAssertFalse(store.hasConflict)
        let saved = await kept.content
        XCTAssertEqual(saved, "Three")
    }

    func test_thePageIsInTheSidebarWithoutMovingAShortcut() async {
        XCTAssertTrue(Destination.everyday.contains(.artifacts))
        XCTAssertNil(Destination.artifacts.shortcutDigit)
        XCTAssertEqual(Destination.inbox.shortcutDigit, 3)
        let kept = Kept(Self.table)
        let client = PreviewCoreClient()
        client.interceptArtifacts { try await kept.answer($0) }
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()))
        await model.openArtifact(1)
        XCTAssertEqual(model.selection, .artifacts)
        let artifact = model.artifacts.opened!.artifact
        await model.askToChange(artifact)
        XCTAssertEqual(model.selection, .chat)
        XCTAssertEqual(model.chat.composer, "Change artifact 1: ", "a bot's title never becomes the owner's words")
    }

    // MARK: Links

    func test_onlyWebAddressesAreAskedAboutAndHiddenPartsShow() {
        for bad in ["file:///etc/hosts", "javascript:alert(1)", "https://me@example.com", "https://me:pw@example.com", "mailto:a@b.c", "/x", "https:///x", ""] {
            XCTAssertNil(ArtifactLink(bad), bad)
        }
        let link = ArtifactLink("https://example.com:8443/a?b=c")
        XCTAssertEqual(link?.host, "example.com:8443")
        XCTAssertEqual(link?.shown, "https://example.com:8443/a?b=c")
        if let lookalike = ArtifactLink("https://аpple.com/") { XCTAssertTrue(lookalike.host.hasPrefix("xn--"), lookalike.host) }
        XCTAssertEqual(ArtifactLink.revealed("a\u{202E}b c"), "a\\u{202e}b\\u{20}c")
        XCTAssertEqual(ArtifactLink.from(held: ArtifactLink.held("https://example.com/?a=1&b=%20#x")!)?.url.absoluteString, "https://example.com/?a=1&b=%20#x")
        XCTAssertNil(ArtifactLink.from(held: URL(string: "https://example.com")!))
    }

    func test_aDocumentsLinksCarryNoAddressTheMacWouldOpen() {
        let text = ArtifactDocumentView.styled("See [here](https://example.com/x), [this](file:///etc/hosts) and ![pic](https://example.com/p.png)")
        let links = text.runs.compactMap(\.link)
        XCTAssertFalse(links.isEmpty)
        XCTAssertTrue(links.allSatisfy { $0.scheme == "heron-artifact-link" }, "\(links)")
        XCTAssertTrue(text.runs.allSatisfy { $0.imageURL == nil })
    }

    // MARK: Documents and files

    func test_markdownIsReadInParts() {
        let text = "# Plan\n\nOne\ntwo\n\n- a\n  - [x] b\n2. c\n> said\n\n---\n| A | B |\n|---|:-:|\n| 1 |\n```\n# not a heading\n```\n**bold** line"
        XCTAssertEqual(ArtifactBlock.parse(text), [
            .heading(1, "Plan"), .paragraph("One two"), .item(mark: .bullet, depth: 0, "a"), .item(mark: .check(true), depth: 1, "b"),
            .item(mark: .number("2."), depth: 0, "c"), .quote("said"), .rule, .table(header: ["A", "B"], rows: [["1", ""]]),
            .code("# not a heading"), .paragraph("**bold** line"),
        ])
        XCTAssertEqual(ArtifactBlock.parse("```\nnever closed"), [.code("never closed")])
    }

    func test_tickingChangesOneBoxOfTheText() {
        let text = "- [ ] Tram\n```\n- [ ] Tram\n```\n- [ ] Tram"
        XCTAssertEqual(ArtifactBlock.checks(in: text), ["Tram", "Tram"])
        XCTAssertEqual(ArtifactBlock.ticking(text, box: 1, true), "- [ ] Tram\n```\n- [ ] Tram\n```\n- [x] Tram")
    }

    func test_theCoreSaysWhenOneChanged() throws {
        let event = try CoreWire.envelope(Data(#"{"type":"artifact_changed","id":7,"seq":4}"#.utf8)).event
        XCTAssertEqual(event?.kind, .artifactChanged)
    }

    func test_aFileFromOutsideIsMarkedLikeADownload() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertEqual(ArtifactFile.name(for: "../a/b: c\n", format: "csv"), "a b c.csv")
        XCTAssertEqual(ArtifactFile.name(for: "//", format: "md"), "Artifact.md")
        for marked in [true, false] {
            let file = dir.appendingPathComponent("\(marked).html")
            try ArtifactFile.write(Data("x".utf8), to: file, marked: marked)
            let found = try file.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties
            XCTAssertEqual(found?["LSQuarantineAgentName"] as? String, marked ? "Heron" : nil)
        }
    }

    func test_anExportThatFailsLeavesTheFileThatWasThere() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("page.html")
        try Data("prior".utf8).write(to: file)
        XCTAssertThrowsError(try ArtifactFile.write(Data("new".utf8), to: file, marked: true) { _ in throw CoreError.failed("No mark.") })
        XCTAssertEqual(try Data(contentsOf: file), Data("prior".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["page.html"])
        try ArtifactFile.write(Data("new".utf8), to: file, marked: true)
        XCTAssertEqual(try Data(contentsOf: file), Data("new".utf8))
        XCTAssertNotNil(try file.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["page.html"])
    }

    // MARK: Pages

    func test_aPageGetsOneLoadAndItsLinksOnlyAsk() {
        func answer(_ url: String, clicked: Bool = false, main: Bool = true, loaded: Bool = true) -> ArtifactPageGuard.Answer {
            ArtifactPageGuard.answer(to: URL(string: url), clicked: clicked, isMainFrame: main, hasLoaded: loaded)
        }
        XCTAssertEqual(answer("about:blank", loaded: false), .load)
        XCTAssertEqual(answer("https://example.com", loaded: false), .refuse)
        XCTAssertEqual(answer("about:blank"), .refuse)
        XCTAssertEqual(answer("heron-page-link:2", clicked: true), .ask(link: 2))
        for bad in ["heron-page-link:2x", "heron-page-link:-1", "heron-page-link:", "about:blank#2", "https://example.com/heron-page-link:2", "file:///etc/hosts", "data:text/html,x"] {
            XCTAssertEqual(answer(bad, clicked: true), .refuse, bad)
        }
        XCTAssertEqual(answer("heron-page-link:2"), .refuse, "only a click asks")
    }

    func test_aClickOnALinkInThePageIsOnlyTold() async throws {
        let loadedRules = await ArtifactPageRules.load()
        let view = ArtifactWebView.make(rules: try XCTUnwrap(loadedRules, "no rule list, no page"))
        var told: [Int] = []
        let policy = ArtifactPageGuard(onLink: { told.append($0) }, onStopped: {})
        view.navigationDelegate = policy
        view.uiDelegate = policy
        view.loadHTMLString("<html><body><a href=\"heron-page-link:0\">a</a><a id=\"second\" href=\"heron-page-link:1\">b</a></body></html>", baseURL: nil)
        var links = 0
        for _ in 0..<100 where links < 2 {
            try await Task.sleep(for: .milliseconds(50))
            links = try await view.evaluateJavaScript("document.links.length") as? Int ?? 0
        }
        XCTAssertEqual(links, 2)
        // The owner may say no and press the same link again.
        for count in 1...2 {
            _ = try await view.evaluateJavaScript("document.getElementById('second').click(); 0")
            for _ in 0..<100 where told.count < count { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertEqual(told, Array(repeating: 1, count: count))
        }
        try await Task.sleep(for: .milliseconds(500))
        let place = try await view.evaluateJavaScript("location.href") as? String
        XCTAssertEqual(place, "about:blank", "the page stayed where it was")
        XCTAssertFalse(view.canGoBack)
    }

    /// The web view on its own, given a page the core would never let through.
    func test_theWebViewRunsNothingAndConnectsToNothing() async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        let connected = Flag()
        listener.newConnectionHandler = { connection in connected.raise(); connection.cancel() }
        let ready = expectation(description: "listening")
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.start(queue: .global())
        defer { listener.cancel() }
        await fulfillment(of: [ready], timeout: 10)
        let port = try XCTUnwrap(listener.port?.rawValue)

        let loadedRules = await ArtifactPageRules.load()
        let view = ArtifactWebView.make(rules: try XCTUnwrap(loadedRules, "no rule list, no page"))
        let policy = ArtifactPageGuard(onLink: { _ in }, onStopped: {})
        view.navigationDelegate = policy
        view.uiDelegate = policy
        let base = "http://127.0.0.1:\(port)"
        let pixel = "data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7"
        view.loadHTMLString("""
            <html><head><title>before</title><link rel="stylesheet" href="\(base)/a.css"><style>@import url("\(base)/b.css"); p{background:url("\(base)/c.png")}</style></head>
            <body><p>x</p><img id="own" src="\(pixel)"><img src="\(base)/d.png"><iframe src="\(base)/e"></iframe><video autoplay src="\(base)/f.mp4"></video>
            <script>document.title = "ran"; fetch("\(base)/g")</script><meta http-equiv="refresh" content="0;url=\(base)/h"></body></html>
            """, baseURL: nil)
        let deadline = ContinuousClock.now + .seconds(10)
        try await Task.sleep(for: .seconds(2))
        let imageReady = "document.readyState === 'complete' && document.getElementById('own')?.complete === true"
        while try await view.evaluateJavaScript(imageReady) as? Bool != true {
            guard ContinuousClock.now < deadline else {
                XCTFail("The local page and its embedded picture did not finish loading")
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertFalse(connected.isRaised, "the page reached a server")
        let title = try await view.evaluateJavaScript("document.title") as? String
        XCTAssertEqual(title, "before", "the page ran its script")
        let width = try await view.evaluateJavaScript("document.getElementById('own').naturalWidth") as? Int
        XCTAssertEqual(width, 1, "a picture written into the page still shows")
        XCTAssertFalse(view.allowsLinkPreview)
        XCTAssertFalse(view.isInspectable)
        XCTAssertFalse(view.configuration.websiteDataStore.isPersistent)
        XCTAssertTrue(view.registeredDraggedTypes.isEmpty)
    }

    func test_onlyOneFileMakesAWebView() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 50)
        let naming = try files.filter { try String(contentsOf: $0, encoding: .utf8).contains("WKWebView") }.map(\.lastPathComponent)
        XCTAssertEqual(naming, ["ArtifactPage.swift"])
    }

    // MARK: Pictures for a reviewer

    func test_renderTheScreens() async throws {
        guard let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty else { throw XCTSkip("HERON_PROOF_DIR is not set") }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let client = PreviewCoreClient()
        let rows = [Self.row(1, kind: "tracker", task: "1", pinned: true, title: "Garden jobs", preview: "Job\\tDone\\nPrune the roses\\t✓\\nFix the gate\\t–"),
                    Self.row(2, title: "Week plan", preview: "Monday: plant the beans\\nTuesday: water everything twice"),
                    Self.row(3, kind: "page", pinned: true, outside: true, title: "Seed prices", preview: "Seed prices\\nBeans, peas and squash compared")]
        client.interceptArtifacts { request in
            switch request {
            case .all: return Data(#"{"artifacts":[\#(rows.joined(separator: ","))]}"#.utf8)
            case .show(let id, _):
                let content = id == 1 ? #"{"columns":[{"name":"Job","type":"text"},{"name":"Done","type":"check"},{"name":"Who","type":"choice","options":["Me","Nova"]}],"rows":[["Prune the roses","true","Me"],["Fix the gate","false",""]]}"#
                    : "# Week plan\n\nA quiet week. See [the forecast](https://example.com).\n\n## Monday\n\n- [x] Plant the beans\n- [ ] Buy a hose\n\n| Day | Water |\n|---|---|\n| Tuesday | Twice |"
                let text = String(data: try JSONEncoder().encode(content), encoding: .utf8)!
                return Data(#"{"artifact":\#(rows[id - 1]),"shown_version":1,"shown_title":"\#(id == 1 ? "Garden jobs" : "Week plan")","content":\#(text),"links":[],"versions":[{"version":1,"by_owner":false,"created_at":1795003200}]}"#.utf8)
            default: return nil
            }
        }
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        await model.artifacts.load()
        await model.tasks.load()
        func write<V: View>(_ view: V, _ name: String, _ size: CGSize, dark: Bool = false) throws {
            let theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: dark)
            let content = view.environment(\.colorScheme, dark ? .dark : .light).environment(\.heronTheme, theme)
                .frame(width: size.width, height: size.height, alignment: .topLeading).background(theme.window)
            let png = try XCTUnwrap(NSBitmapImageRep(cgImage: try Snapshot.renderHosted(content, size: size, dark: dark)).representation(using: .png, properties: [:]))
            XCTAssertGreaterThan(png.count, 2_000, "\(name) drew something")
            try png.write(to: dir.appendingPathComponent("artifacts-\(name).png"))
        }
        let page = CGSize(width: 900, height: 620)
        try write(ArtifactsView(model: model), "cards", page)
        try write(ArtifactsView(model: model), "cards-dark", page, dark: true)
        try write(TasksView(model: model), "tasks", page)
        try write(SidebarView(model: model), "sidebar", CGSize(width: 260, height: 780))
        await model.openArtifact(1)
        try write(ArtifactsView(model: model), "tracker", page)
        await model.openArtifact(2)
        try write(ArtifactsView(model: model), "document", page)
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false
    func raise() { lock.withLock { raised = true } }
    var isRaised: Bool { lock.withLock { raised } }
}
