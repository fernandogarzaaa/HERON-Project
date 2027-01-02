import XCTest
import SwiftUI
import HeronAvatar
import HeronCore
@testable import HeronUI

/// The Projects page: what the core answers, what the owner presses, and pictures of it with `HERON_PROOF_DIR`.
@MainActor
final class ProjectsStoreTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_795_003_200)

    /// Answers the page's requests from fixed text and keeps what was asked.
    private actor Core {
        var asked: [IntelligenceRequest] = []
        var list: String
        var page: String
        init(list: String = ProjectsStoreTests.list(), page: String = ProjectsStoreTests.page) { self.list = list; self.page = page }
        func set(list: String) { self.list = list }
        func answer(_ r: IntelligenceRequest) -> Data? {
            asked.append(r)
            switch r {
            case .projectsOverview: return Data(list.utf8)
            case .projectOverview: return Data(page.utf8)
            case .saveProject: return Data(#"{"id":7}"#.utf8)
            case .judgeProjects: return Data(#"{"looked":true}"#.utf8)
            case .separate: return Data(#"{"project_id":9}"#.utf8)
            case .moveSession, .findProjects, .answerProject, .addContext, .deleteContext: return Data("{}".utf8)
            default: return nil
            }
        }
        func count(_ r: IntelligenceRequest) -> Int { asked.filter { String(describing: $0) == String(describing: r) }.count }
    }

    nonisolated static func list(result: Int = 1_795_000_000, ai: Bool = false, allowed: Bool = true) -> String {
        """
        {"projects":[
          {"project":{"id":1,"name":"Open a small café","summary":"Find a place, sort the permits and open in June.","archived":false,"revision":1,"created_at":1,"updated_at":1},
           "found":null,"chats":5,"results":7,"agents":[{"id":"heron","name":"Heron"},{"id":"a1","name":"Moss"}],"last_result_at":\(result),"changed_at":1795000000,"state":"waiting","state_chat":"Suppliers"},
          {"project":{"id":2,"name":"Website for the café","summary":"","archived":false,"revision":1,"created_at":1,"updated_at":1},
           "found":{"made":true,"about":"A one-page site with the menu","tools":["Claude Code","Codex"],"sessions":12},"chats":0,"results":0,"agents":[],"last_result_at":null,"changed_at":1794900000,"state":null,"state_chat":null},
          {"project":{"id":3,"name":"Learn Spanish","summary":"Twenty minutes a day before the trip.","archived":false,"revision":1,"created_at":1,"updated_at":1},
           "found":null,"chats":2,"results":1,"agents":[{"id":"heron","name":"Heron"}],"last_result_at":1,"changed_at":1794000000,"state":"a state of a later version","state_chat":"Verbs"},
          {"project":{"id":4,"name":"Old flat","summary":"","archived":true,"revision":1,"created_at":1,"updated_at":1},
           "found":null,"chats":1,"results":0,"agents":[],"last_result_at":null,"changed_at":1,"state":null,"state_chat":null}],
         "finding":{"allowed":\(allowed),"on":true,"ai":\(ai),"asks":[{"id":"q1","kind":"join","one":"cafe-site","tool":null,"project":"Website for the café"},
           {"id":"q2","kind":"put","one":"Menu prices","tool":"Codex","project":"Open a small café"}],"loose":2,"problem":null}}
        """
    }

    nonisolated static let page = """
    {"project":{"id":1,"name":"Open a small café","summary":"Find a place, sort the permits and open in June.","archived":false,"revision":1,"created_at":1,"updated_at":1},
     "waiting":[{"kind":"parked","id":"1","tool":"send_email","summary":"Send the order to the coffee supplier","outside":true,"session_id":"c1","session_title":"Suppliers","agent":{"id":"heron","name":"Heron"}}],
     "chats":[{"id":"c1","title":"Suppliers","updated_at":1795000000,"archived":false,"agent":{"id":"heron","name":"Heron"},"outside":true,"state":"waiting"},
              {"id":"c2","title":"Compare three places","updated_at":1795000000,"archived":false,"agent":{"id":"heron","name":"Heron"},"outside":false,"state":"working"},
              {"id":"c3","title":"Permits","updated_at":1794900000,"archived":false,"agent":{"id":"heron","name":"Heron"},"outside":false,"state":"finished"}],
     "results":[{"id":11,"kind":"tracker","title":"Budget","preview":"Rent, machines","version":2,"outside":false,"secret":false,"owner_edited":false,"pinned":false,"session_id":"c3","session_title":"Permits","task_id":null,"agent":"Heron","created_at":1,"updated_at":1795000000},
                {"id":12,"kind":"document","title":"Everything on one page","preview":"In short","version":1,"outside":false,"secret":false,"owner_edited":false,"pinned":false,"session_id":"c3","session_title":"Permits","task_id":null,"agent":"Heron","created_at":1,"updated_at":1}],
     "files":[{"path":"/tmp/floor plan.pdf","session_id":"c2","updated_at":1,"outside":false}],
     "notes":[{"id":5,"project_id":1,"kind":"constraint","content":"Rent stays under ₱60,000 a month","source_ref":null,"provenance":"owner","created_at":1}],
     "found":{"made":false,"about":"","places":["cafe-site","cafe-menu"],"problem":null,"sessions":[
        {"key":"claude:1","session_ref":"r","tool":"Claude Code","title":"Build the menu page","folder":"/tmp/cafe-site","branch":"main","model":"","stop":{"why":"limited","resets_at":null,"detail":null},"last_activity":1794990000,"continued_in":null},
        {"key":"codex:2","session_ref":"r","tool":"Codex","title":"Fix the map","folder":"/tmp/cafe-site","branch":"main","model":"","stop":{"why":"finished","resets_at":null,"detail":null},"last_activity":1794980000,"continued_in":"c3"}]},
     "together":{"session_id":"c9","artifact_id":12}}
    """

    private func make(_ core: Core = Core()) -> (PreviewCoreClient, AppModel) {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: now)
        for (id, title) in [("c1", "Suppliers"), ("c4", "Plan the Lisbon trip"), ("c5", "Northwind invoice questions")] { client.seedSession(id: id, title: title, origin: "user") }
        client.interceptIntelligence { await core.answer($0) }
        return (client, AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam"))
    }

    // MARK: The cards

    func test_cardsSayHowEachProjectStands() async {
        let (_, model) = make()
        await model.projects.load()
        let store = model.projects
        XCTAssertEqual(store.loadState, .loaded)
        XCTAssertEqual(store.active.map(\.id), [1, 2, 3])
        XCTAssertEqual(store.archived.map(\.id), [4])
        XCTAssertEqual(store.active.map { store.state(of: $0) }, ["Waiting for your yes", "Nothing running", "Nothing running"])
        XCTAssertEqual(store.active.map { ProjectsStore.counts($0) }, ["5 chats · 7 results", "12 AI sessions", "2 chats · 1 result"])
        XCTAssertEqual(store.active[1].purpose, "A one-page site with the menu")
        XCTAssertEqual(store.finding?.asks.map { ProjectsView.question($0) }, ["Are “cafe-site” and “Website for the café” the same project?", "Does the Codex session “Menu prices” belong to “Open a small café”?"])
    }

    func test_aResultIsNewOnlyAfterTheProjectWasSeen() async throws {
        let core = Core()
        let (_, model) = make(core)
        let store = model.projects
        await store.load()
        XCTAssertFalse(store.rows.contains { store.hasNews($0) }, "what was there at the first look is not new")
        await core.set(list: Self.list(result: Int(Date().timeIntervalSince1970) + 60))
        await store.refresh()
        XCTAssertTrue(store.hasNews(try XCTUnwrap(store.rows.first)))
    }

    func test_noModelIsAskedUntilTheOwnerSaysYes() async {
        let core = Core()
        let (_, model) = make(core)
        await model.projects.load()
        XCTAssertTrue(model.projects.offersAI)
        var asked = await core.count(.judgeProjects)
        XCTAssertEqual(asked, 0)
        await core.set(list: Self.list(ai: true))
        await model.projects.setAI(true)
        asked = await core.count(.judgeProjects)
        XCTAssertEqual(asked, 1)
        XCTAssertFalse(model.projects.offersAI)
    }

    func test_turnedDownOfferStaysAway() async {
        let defaults = TestDefaults.make(), core = Core(), (client, _) = make(core)
        let store = ProjectsStore(client: client, defaults: defaults)
        await store.load()
        store.hideOffer()
        XCTAssertFalse(store.offersAI)
        let next = ProjectsStore(client: client, defaults: defaults)
        await next.load()
        XCTAssertFalse(next.offersAI)
    }

    func test_removingAFoundProjectArchivesIt() async throws {
        let core = Core()
        let (_, model) = make(core)
        await model.projects.load()
        await model.projects.save(model.projects.active[1].project, archived: true)
        let asked = await core.count(.saveProject(2, name: "Website for the café", summary: "", archived: true))
        XCTAssertEqual(asked, 1)
    }

    func test_aFailedChangeSaysWhy() async {
        let (client, model) = make()
        await model.projects.load()
        let core = Core()
        client.interceptIntelligence { request in
            if case .moveSession = request { throw CoreError.failed("Heron is still working there.") }
            return await core.answer(request)
        }
        let moved = await model.projects.move(["c1"], to: 1)
        XCTAssertFalse(moved)
        XCTAssertEqual(model.projects.error, CoreError.failed("Heron is still working there.").localizedDescription)
        XCTAssertFalse(model.projects.busy)
        let made = await model.projects.create(name: "New", purpose: "", chats: ["c1"])
        XCTAssertEqual(made, 7, "the project is there, even if a chat could not be moved")
        XCTAssertNotNil(model.projects.error)
    }

    // MARK: One project

    func test_aProjectHoldsEverythingInOnePlace() async throws {
        let (_, model) = make()
        await model.openProject(1)
        XCTAssertEqual(model.selection, .projects)
        let page = try XCTUnwrap(model.projects.page)
        XCTAssertEqual(page.waiting.first?.parked, 1)
        XCTAssertEqual(page.chats.map(\.standing), [.waiting, .working, .finished])
        XCTAssertEqual(page.results.map(\.title), ["Budget", "Everything on one page"])
        XCTAssertEqual(page.files.first?.name, "floor plan.pdf")
        XCTAssertEqual(page.notes.map(\.content), ["Rent stays under ₱60,000 a month"])
        XCTAssertEqual(page.found?.sessions.map(\.continuedIn), [nil, "c3"])
        XCTAssertEqual(page.found?.sessions.first?.session.canContinue, true)
        XCTAssertEqual(page.together?.artifactId, 12)
    }

    func test_reviewOpensTheStepThatWaits() async throws {
        let (_, model) = make()
        await model.openProject(1)
        await model.review(try XCTUnwrap(model.projects.page?.waiting.first))
        XCTAssertEqual(model.selection, .inbox)
        XCTAssertEqual(model.inbox.selection, .parked(1))
    }

    func test_theSidebarClosesTheProjectAndForgetsTheWayBack() async throws {
        let (_, model) = make()
        await model.openProject(1)
        let project = try XCTUnwrap(model.projects.page?.project)
        await model.openArtifact(12, from: project)
        XCTAssertEqual(model.selection, .artifacts)
        XCTAssertEqual(model.projects.leadsBack, project)
        model.go(.artifacts)
        XCTAssertNil(model.projects.leadsBack)
        await model.openArtifact(12, from: project)
        await model.openArtifact(12)
        XCTAssertNil(model.projects.leadsBack, "a page opened from elsewhere doesn't lead to a project")
    }

    func test_startingInAProjectSendsTheWordsThere() async throws {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: now)
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        await model.chat.loadSessions()
        let made = await model.projects.create(name: "Café", purpose: "", chats: [])
        let id = try XCTUnwrap(made)
        await model.start("Find three places", in: id, with: nil)
        XCTAssertEqual(model.selection, .chat)
        XCTAssertEqual(client.sentMessages, ["Find three places"])
        XCTAssertEqual(model.chat.projectID, id)
    }

    // MARK: Pictures

    func test_renderTheScreens() async throws {
        guard let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty else { throw XCTSkip("HERON_PROOF_DIR is not set") }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for dark in [false, true] {
            let (_, model) = make()
            await model.looks.load()
            await model.chat.loadSessions()
            await model.projects.load()
            func write<V: View>(_ view: V, _ name: String, _ size: CGSize) throws {
                let theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: dark)
                let content = view.environment(\.colorScheme, dark ? .dark : .light).environment(\.heronTheme, theme).environment(\.heronSnapshotMode, true).environment(\.heronFlatScroll, true)
                    .frame(width: size.width, height: size.height, alignment: .topLeading).background(theme.window)
                let png = try XCTUnwrap(NSBitmapImageRep(cgImage: try Snapshot.renderHosted(content, size: size, dark: dark)).representation(using: .png, properties: [:]))
                XCTAssertGreaterThan(png.count, 2_000)
                try png.write(to: dir.appendingPathComponent("projects-\(name)-\(dark ? "dark" : "light").png"))
            }
            try write(ProjectsView(model: model), "1-list", CGSize(width: 980, height: 820))
            try write(NewProjectSheet(model: model) {}, "3-new", CGSize(width: 480, height: 560))
            await model.openProject(1)
            try write(ProjectsView(model: model), "2-page", CGSize(width: 980, height: 980))
            try write(ProjectsView(model: model), "2-page-narrow", CGSize(width: 620, height: 1300))
        }
    }
}
