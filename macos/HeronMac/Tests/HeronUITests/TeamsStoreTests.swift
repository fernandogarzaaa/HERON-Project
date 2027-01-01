import XCTest
import HeronCore
@testable import HeronUI

@MainActor
final class TeamsStoreTests: XCTestCase {
    private func makeClient() -> PreviewCoreClient {
        PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: Date(timeIntervalSince1970: 1_795_003_200))
    }

    private nonisolated static let accounts = Data(#"{"accounts":[{"id":"a","name":"ChatGPT","provider":"codex-cli","provider_name":"Codex","model":"gpt","has_key":false,"cli":true},{"id":"b","name":"Gemini","provider":"http","provider_name":"Gemini key","model":"gem","has_key":true,"cli":false,"blocked":"Its key is missing."}],"presets":[{"id":"ollama","name":"Ollama","provider":"http","base_url":"http://localhost:11434/v1","key_page":""},{"id":"openai","name":"OpenAI","provider":"http","base_url":"https://api.openai.com/v1","key_page":"https://platform.openai.com/api-keys"}],"clis":[{"id":"codex-cli","name":"Codex","installed":true,"separate_login":true,"sign_in":[],"models":["gpt"]}]}"#.utf8)
    private nonisolated static let plan = Data(#"{"members":[{"name":"Heron","model":"h","strengths":[]},{"name":"ChatGPT","model":"gpt","strengths":[]}],"roles":{"lead":0,"builder":1,"reviewer":0,"researcher":0},"benchmarks_read":"2026-12-21"}"#.utf8)

    func test_aNewTeamStartsFromTheOwnersAccountsAndTheirRoles() async throws {
        let client = makeClient()
        client.interceptTeams { request in
            switch request {
            case .accounts: Self.accounts
            case .plan: Self.plan
            case .start(_, _, _, let copy): copy == TeamCopy(folder: "/work/site") ? Data(#"{"session_id":"team-1","run_id":"r"}"#.utf8) : nil
            default: nil
            }
        }
        let store = TeamsStore(client: client)
        await store.load()
        XCTAssertNil(store.loadError)
        let candidates = store.candidates(agents: [], heronModel: "h")
        XCTAssertEqual(candidates.map(\.name), ["Heron's model", "ChatGPT", "Gemini"])
        await store.keepPicks(among: candidates)
        XCTAssertEqual(store.picks, [.heron, .account("a")], "an account that can't be used is not picked")
        XCTAssertEqual(store.roles?[.builder], 1)
        XCTAssertFalse(store.canStart, "a team needs a goal")
        store.goal = "Add tests"
        store.startsInCopy = true
        store.copyFolder = URL(fileURLWithPath: "/work/site")
        let chat = await store.start()
        XCTAssertEqual(chat, "team-1")
        XCTAssertEqual(store.goal, "")
        XCTAssertFalse(store.startsInCopy, "the choice is for one team")
        await store.setPicked(.heron, false)
        XCTAssertNil(store.roles, "one bot is not a team")
    }

    func test_aKeyAloneConnectsAModel() async {
        let client = makeClient()
        client.interceptTeams { request in
            switch request {
            case .accounts:
                Data(#"{"accounts":[],"presets":[{"id":"anthropic","name":"Claude","provider":"anthropic","base_url":"https://api.anthropic.com","key_page":"https://console.anthropic.com","key_starts":["sk-ant-api"]},{"id":"openai","name":"OpenAI","provider":"http","base_url":"https://api.openai.com/v1","key_page":"https://platform.openai.com/api-keys","key_starts":["sk-proj-"]},{"id":"ollama","name":"Ollama","provider":"http","base_url":"http://localhost:11434/v1","key_page":"","key_starts":[]}],"clis":[]}"#.utf8)
            case .connectKey("sk-proj-1", provider: "openai", model: ""): Data(#"{"account":null,"models":["one","two"],"main":false}"#.utf8)
            case .connectKey("sk-proj-1", provider: "openai", model: "two"):
                Data(#"{"account":{"id":"n","name":"ChatGPT","provider":"http","provider_name":"OpenAI","model":"two","has_key":true,"cli":false},"models":["one","two"],"main":true}"#.utf8)
            default: throw CoreError.failed("That does not look like an API key.")
            }
        }
        let store = TeamsStore(client: client)
        await store.load()
        XCTAssertEqual(store.keyPresets.map(\.id), ["anthropic", "openai"], "a model on this Mac needs no key")
        XCTAssertEqual(store.keyProvider, "anthropic")
        store.key = "bad"
        var main = await store.connectKey()
        XCTAssertFalse(main)
        XCTAssertEqual(store.keyError, "That does not look like an API key.")
        store.key = "sk-proj-1"
        XCTAssertEqual(store.keyProvider, "openai", "the key says whose it is")
        XCTAssertNil(store.keyError)
        XCTAssertTrue(store.keyLoadsModels)
        store.keyModel = "two"
        store.key = "sk-proj-12"
        XCTAssertEqual(store.keyModel, "two", "a corrected key keeps the chosen model")
        store.key = "sk-1"
        XCTAssertFalse(store.keyLoadsModels, "nobody knows whose key this is, so the owner asks for the list")
        store.keyProvider = "anthropic"
        XCTAssertEqual(store.keyModel, "", "another provider has other models")
        store.key = "sk-proj-1"
        main = await store.connectKey()
        XCTAssertFalse(main)
        XCTAssertEqual(store.keyMenu.models, ["one", "two"])
        store.keyModel = "two"
        main = await store.connectKey()
        XCTAssertTrue(main)
        XCTAssertEqual(store.key, "", "the key does not stay in the form")
        XCTAssertEqual(store.keyModel, "")
        XCTAssertEqual(store.keyNote, "ChatGPT works, with two. Heron uses it from now on.")
    }

    func test_theAccountFormAsksForAnAddressOnlyWhenHeronDoesNotKnowIt() async {
        let client = makeClient()
        client.interceptTeams { if case .accounts = $0 { Self.accounts } else { nil } }
        let store = TeamsStore(client: client)
        await store.load()
        XCTAssertEqual(store.draftKind, "cli:codex-cli")
        XCTAssertFalse(store.draftNeedsURL)
        store.draftKind = "key:openai"
        XCTAssertFalse(store.draftNeedsURL)
        XCTAssertEqual(store.draftURL, "https://api.openai.com/v1")
        store.draftKind = "key:ollama"
        XCTAssertTrue(store.draftNeedsURL)
        store.draftKind = "key:other"
        XCTAssertTrue(store.draftNeedsURL)
        XCTAssertEqual(store.draftURL, "")
    }

    func test_anAgentsAccountIsSavedAndCleared() async throws {
        let client = makeClient()
        _ = try await client.addAgent(name: "Mango")
        let store = AgentsStore(client: client)
        await store.load()
        store.beginEdit(try XCTUnwrap(store.agents.first { $0.id == "mango" }), desktop: .ask)
        store.draftAccount = "a"
        await store.saveEdit(desktop: .ask)
        let saved = try XCTUnwrap(store.agents.first { $0.id == "mango" })
        XCTAssertEqual(saved.account, "a")
        store.beginEdit(saved, desktop: .ask)
        XCTAssertEqual(store.draftAccount, "a")
        store.draftAccount = ""
        await store.saveEdit(desktop: .ask)
        XCTAssertNil(store.agents.first { $0.id == "mango" }?.account)
    }

    func test_aStarterFillsTheEditorAndIsSavedOnlyWhenAsked() async throws {
        let client = makeClient()
        _ = try await client.addAgent(name: "Mango")
        let store = AgentsStore(client: client)
        await store.load()
        store.beginEdit(try XCTUnwrap(store.agents.first { $0.id == "mango" }), desktop: .ask)
        let starter = try JSONDecoder().decode(AgentStarter.self, from: Data(#"{"id":"r","title":"Careful reviewer","personality":"Kind.","expertise":["code review","security"],"instructions":"Check the result."}"#.utf8))
        store.start(from: starter)
        XCTAssertEqual(store.draftExpertise, "code review, security")
        XCTAssertEqual(store.agents.first { $0.id == "mango" }?.identity, AgentIdentity())
        store.draftExpertise = "code review, , security "
        await store.saveEdit(desktop: .ask)
        let saved = try XCTUnwrap(store.agents.first { $0.id == "mango" })
        XCTAssertEqual(saved.identity, AgentIdentity(title: "Careful reviewer", personality: "Kind.", expertise: ["code review", "security"]))
        XCTAssertEqual(saved.instructions, "Check the result.")
    }

    func test_aTeamChatOpenedMidTurnShowsTheTurnFromItsStart() async throws {
        let client = makeClient()
        client.interceptTeams { _ in
            Data(#"{"session_id":"t","title":"Team","status":"working","busy":true,"turn":0,"turn_text":"**Maker** · builder\n\nI will","seq":7,"members":[],"tasks":[]}"#.utf8)
        }
        client.seedTeamChat(id: "t")
        let chat = ChatStore(client: client)
        await chat.open(id: "t")
        XCTAssertEqual(chat.messages.last?.text, "**Maker** · builder\n\nI will")
        chat.handle(CoreEvent(seq: 8, sessionID: "t", runID: "r", kind: .text(" start.")))
        XCTAssertEqual(chat.messages.last?.text, "**Maker** · builder\n\nI will start.")
        XCTAssertTrue(chat.isRunning)
    }

    func test_remoteTeamTurnOwnsTheStopButtonUntilItsReplyFinishes() async throws {
        let client = makeClient()
        client.seedTeamChat(id: "t")
        client.interceptTeams { _ in
            Data(#"{"session_id":"t","status":"stopped","busy":false,"members":[{"name":"Maker","roles":["builder"],"model":"m","account_name":"A","standing_in":false}],"tasks":[]}"#.utf8)
        }
        let chat = ChatStore(client: client)
        await chat.open(id: "t")
        chat.handle(CoreEvent(sessionID: "t", runID: "old", kind: .session(id: "t", runID: "old")))
        chat.handle(CoreEvent(sessionID: "t", runID: "old", kind: .error(message: "Failed", code: nil, provider: nil, version: nil)))
        let failed = try XCTUnwrap(chat.messages.last)
        XCTAssertNotNil(failed.error)

        chat.handle(CoreEvent(sessionID: "t", runID: "new", kind: .teamTurn(bot: "Maker")))
        chat.handle(CoreEvent(sessionID: "t", runID: "old", kind: .runEnd))
        XCTAssertTrue(chat.isRunning)
        XCTAssertEqual(chat.team?.busy, true)
        XCTAssertEqual(chat.runStatusLine, "Maker is working. Esc stops the team.")
        XCTAssertEqual(chat.messages.dropLast().last, failed)
        XCTAssertEqual(chat.messages.last?.finished, false)
        XCTAssertNil(chat.messages.last?.error)
        client.failCancels(with: .failed("Offline"))
        await chat.stop()
        XCTAssertEqual(chat.composerError?.actions, [.stopReply])
        XCTAssertTrue(chat.isRunning)
        chat.handle(CoreEvent(sessionID: "t", runID: "new", kind: .text("Finished.")))
        chat.handle(CoreEvent(sessionID: "t", runID: "new", kind: .done(text: "Finished.", title: nil)))
        XCTAssertFalse(chat.isRunning)
        XCTAssertEqual(chat.team?.busy, false)
        XCTAssertEqual(chat.messages.last?.text, "Finished.")
        XCTAssertEqual(chat.messages.last?.finished, true)
        XCTAssertNil(chat.composerError)
    }

    func test_lateStopDoesNotCloseAnotherTeamsApproval() async {
        let client = makeClient()
        client.seedSession(id: "first", title: "First", origin: "user")
        client.seedTeamChat(id: "second")
        let chat = ChatStore(client: client)
        await chat.open(id: "first")
        chat.handle(CoreEvent(sessionID: "first", runID: "old", kind: .teamTurn(bot: "Maker")))
        client.runBeforeCancelReturns {
            await chat.open(id: "second")
            await MainActor.run {
                XCTAssertFalse(chat.isStopping)
                let approval = ApprovalRequest(id: "review", tool: "write_file", summary: "Create a file", risk: "write", detail: "d",
                                               alwaysRule: nil, canAlways: false, canSession: false, tainted: false, outsideSource: nil,
                                               reason: nil, sessionID: "second")
                chat.restore(liveApproval: approval)
            }
        }
        await chat.stop()
        XCTAssertEqual(chat.currentSessionID, "second")
        XCTAssertTrue(chat.isRunning)
        XCTAssertEqual(chat.liveApproval?.id, "review")
        XCTAssertEqual(chat.messages.last?.finished, false)
    }

    func test_lateStopCannotAffectTheNextRunInTheSameChat() async {
        let failures: [CoreError?] = [nil, .failed("Offline"), .coreStopped(details: "Gone")]
        for failure in failures {
            let client = makeClient()
            client.seedSession(id: "t", title: "Team", origin: "user")
            client.failCancels(with: failure)
            let chat = ChatStore(client: client)
            await chat.open(id: "t")
            chat.handle(CoreEvent(sessionID: "t", runID: "old", kind: .teamTurn(bot: "Maker")))
            client.runBeforeCancelReturns {
                await MainActor.run {
                    XCTAssertTrue(chat.isStopping)
                    chat.handle(CoreEvent(sessionID: "t", runID: "new", kind: .teamTurn(bot: "Reviewer")))
                    XCTAssertFalse(chat.isStopping)
                }
            }
            await chat.stop()
            XCTAssertTrue(chat.isRunning)
            XCTAssertNil(chat.composerError)
            XCTAssertNil(chat.messages.last?.error)
            XCTAssertEqual(chat.messages.last?.finished, false)
        }
    }

    func test_remoteTeamTurnKeepsTeamSendsSeparateFromOrdinaryReplies() async {
        let client = makeClient()
        client.seedSession(id: "t", title: "Team", origin: "user")
        client.seedBusySession(id: "s")
        let chat = ChatStore(client: client)
        await chat.open(id: "t")
        chat.handle(CoreEvent(sessionID: "t", runID: "team", kind: .teamTurn(bot: "Maker")))
        chat.composer = "Check this"
        XCTAssertFalse(chat.addsToReply)
        XCTAssertEqual(chat.replyAgentName, "the team")
        chat.share([SharedItem(kind: .document, name: "note.txt", text: "Draft")])
        XCTAssertTrue(chat.canSend)
        XCTAssertFalse(chat.filesWaitForTheReply)
        await chat.stop()
        XCTAssertFalse(chat.isRunning)
        XCTAssertEqual(chat.composer, "Check this")

        await chat.open(id: "s")
        chat.handle(CoreEvent(sessionID: "s", runID: "ordinary", kind: .text("First")))
        chat.handle(CoreEvent(sessionID: "t", runID: "team", kind: .teamTurn(bot: "Maker")))
        XCTAssertTrue(chat.addsToReply)
        XCTAssertFalse(chat.hasTeamTranscript)
        chat.handle(CoreEvent(sessionID: "s", runID: "ordinary", kind: .done(text: "First and last", title: nil)))
        XCTAssertEqual(chat.messages.last?.text, "First and last")
        XCTAssertFalse(chat.isRunning)
    }

    func test_lateTaskRefreshKeepsTheNewSpeakerOrFinishedState() async throws {
        for finished in [false, true] {
            let client = makeClient()
            client.seedTeamChat(id: "t")
            let chat = ChatStore(client: client)
            await chat.open(id: "t")
            chat.handle(CoreEvent(sessionID: "t", runID: "r", kind: .teamTurn(bot: "Maker")))
            client.interceptTeams { request in
                guard request == .team("t") else { return nil }
                await MainActor.run {
                    let next: CoreEvent.Kind = finished ? .done(text: "All done", title: nil) : .teamTurn(bot: "Reviewer")
                    chat.handle(CoreEvent(sessionID: "t", runID: "r", kind: next))
                }
                return Data(#"""
                {"session_id":"t","status":"working","busy":true,"turn":0,"members":[
                  {"name":"Maker","roles":["builder"],"model":"m","account_name":"A","standing_in":false},
                  {"name":"Reviewer","roles":["reviewer"],"model":"m","account_name":"B","standing_in":false}
                ],"tasks":[{"id":1,"title":"Read draft","owner":"Reviewer","state":"review"}]}
                """#.utf8)
            }
            defer { client.interceptTeams(nil) }
            chat.handle(CoreEvent(sessionID: "t", runID: "r", kind: .teamTasks))
            for _ in 0..<500 {
                if chat.team?.tasks.first?.id == 1 { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            let team = try XCTUnwrap(chat.team)
            XCTAssertEqual(team.openTasks, 1)
            XCTAssertEqual(chat.isRunning, !finished)
            XCTAssertEqual(team.busy, !finished)
            XCTAssertEqual(team.turn, finished ? nil : 1)
            if finished {
                XCTAssertNil(chat.runStatusLine)
            } else {
                XCTAssertEqual(chat.runStatusLine, "Reviewer is working. Esc stops the team.")
            }
        }
    }

    func test_remoteTeamTurnWhileOpeningSurvivesAMissingRosterAndReportsFailure() async {
        let client = makeClient()
        client.seedTeamChat(id: "t")
        client.simulateCoreRestart()
        let chat = ChatStore(client: client)
        client.runBeforeSessionReturns { id in
            await MainActor.run {
                chat.handle(CoreEvent(sessionID: id, runID: "new", kind: .session(id: id, runID: "new")))
                chat.handle(CoreEvent(sessionID: id, runID: "new", kind: .teamTurn(bot: "Maker")))
                chat.handle(CoreEvent(sessionID: id, runID: "new", kind: .text("Started.")))
            }
        }
        await chat.open(id: "t")
        XCTAssertTrue(chat.isRunning)
        XCTAssertEqual(chat.messages.last?.text, "Started.")
        XCTAssertNil(chat.messages.last?.error)
        chat.handle(CoreEvent(sessionID: "t", runID: "new", kind: .error(message: "Failed", code: nil, provider: nil, version: nil)))
        XCTAssertFalse(chat.isRunning)
        XCTAssertEqual(chat.messages.last?.error?.title, "Failed")
        XCTAssertEqual(chat.messages.last?.finished, true)
    }

    func test_remoteTeamTurnAlreadyInTheSnapshotIsShownOnce() async {
        let client = makeClient()
        client.seedTeamChat(id: "t")
        client.interceptTeams { _ in
            Data(#"{"session_id":"t","status":"working","busy":true,"turn":0,"turn_text":"One two","seq":7,"members":[],"tasks":[]}"#.utf8)
        }
        let chat = ChatStore(client: client)
        client.runBeforeSessionReturns { id in
            await MainActor.run {
                chat.handle(CoreEvent(seq: 5, sessionID: id, runID: "r", kind: .teamTurn(bot: "Maker")))
                chat.handle(CoreEvent(seq: 6, sessionID: id, runID: "r", kind: .text("One")))
            }
        }
        await chat.open(id: "t")
        XCTAssertEqual(chat.messages.last?.text, "One two")
        chat.handle(CoreEvent(seq: 7, sessionID: "t", runID: "r", kind: .text(" two")))
        chat.handle(CoreEvent(seq: 8, sessionID: "t", runID: "r", kind: .text(" three")))
        chat.handle(CoreEvent(seq: 9, sessionID: "t", runID: "r", kind: .teamTurn(bot: "Gem")))
        chat.handle(CoreEvent(seq: 10, sessionID: "t", runID: "r", kind: .text("Four")))
        XCTAssertEqual(chat.messages.filter { $0.role == .assistant }.map(\.text), ["One two three", "Four"])
        chat.handle(CoreEvent(seq: 11, sessionID: "t", runID: "r", kind: .cancelled))
        XCTAssertFalse(chat.isRunning)
        XCTAssertEqual(chat.team?.busy, false)
    }

    func test_eachBotsTurnIsAMessageOfItsOwn() async {
        let client = makeClient()
        client.seedSession(id: "t", title: "Team", origin: "user")
        let chat = ChatStore(client: client)
        await chat.open(id: "t")
        let before = chat.messages.count
        func event(_ kind: CoreEvent.Kind) -> CoreEvent { CoreEvent(seq: 1, sessionID: "t", runID: "r", kind: kind) }
        chat.handle(event(.teamTurn(bot: "Maker")))
        chat.handle(event(.text("**Maker** · builder\n\nDone.")))
        chat.handle(event(.teamTurn(bot: "Gem")))
        chat.handle(event(.text("**Gem** · reviewer\n\nFine.")))
        chat.handle(event(.teamMessage("Thanks")))
        XCTAssertEqual(chat.messages.dropFirst(before).map(\.text), ["**Maker** · builder\n\nDone.", "**Gem** · reviewer\n\nFine.", "Thanks", ""])
        XCTAssertTrue(chat.isRunning)
        chat.handle(event(.runEnd))
        XCTAssertFalse(chat.isRunning)
    }

    func test_theModelMenuFollowsTheKeyAndKeepsItsListWhenARefreshFails() async {
        let client = makeClient()
        let asked = Asked()
        client.interceptTeams { request in
            guard case let .offeredModels(_, _, key) = request else { return nil }
            if asked.add(key) == 3 { throw CoreError.failed("OpenAI could not be reached.") }
            return Data(#"{"models":["new","old"]}"#.utf8)
        }
        let menu = ModelMenuStore(client: client)
        let key = "sk-proj-long-enough-to-ask"
        func openAI(_ key: String) -> ModelQuestion { .key(provider: "http", baseURL: "https://api.openai.com/v1", key: key) }
        await menu.follow(nil)
        XCTAssertFalse(menu.canRefresh, "there is no key to ask with")
        await menu.follow(openAI("sk-pr"), pause: .zero)
        XCTAssertEqual(asked.keys, [], "half a key is not sent")
        await menu.follow(openAI(key), pause: .zero)
        XCTAssertEqual(menu.models, ["new", "old"])
        await menu.follow(openAI(""), pause: .zero)
        XCTAssertEqual(asked.keys, [key], "the key was saved, and its list stays")
        await menu.refresh()
        await menu.refresh()
        XCTAssertEqual(asked.keys, [key, "", ""])
        XCTAssertEqual(menu.error, "OpenAI could not be reached.")
        XCTAssertEqual(menu.models, ["new", "old"])
        await menu.follow(.key(provider: "http", baseURL: "https://api.anthropic.com/v1", key: ""), loads: false)
        XCTAssertEqual(menu.models, [], "another provider's models are not shown")
        XCTAssertNil(menu.error)
        XCTAssertEqual(asked.keys.count, 3, "a key from the environment waits for the owner to ask")
        await menu.follow(.known(["gpt"]))
        XCTAssertEqual(menu.models, ["gpt"])
        XCTAssertFalse(menu.canRefresh)
    }

    func test_returnInTheModelMenuTakesTheMarkedRow() {
        func rows(_ search: String, selection: String = "") -> ModelRows {
            ModelRows(search: search, models: ["gpt-6-sol", "gpt-6-astra", "o5"], selection: selection, emptyTitle: "Default")
        }
        XCTAssertEqual(rows("").rows.map(\.value), ["", "gpt-6-sol", "gpt-6-astra", "o5"])
        XCTAssertNil(rows("").start(search: ""), "Return changes nothing before a row is marked")
        XCTAssertEqual(rows("", selection: "mine").rows.map(\.value), ["", "mine", "gpt-6-sol", "gpt-6-astra", "o5"])
        let found = rows("GPT-6")
        XCTAssertEqual(found.rows.map(\.value), ["gpt-6-sol", "gpt-6-astra", "GPT-6"])
        XCTAssertEqual(found.start(search: "GPT-6"), "gpt-6-sol", "a search takes a model from the list, not the words searched for")
        XCTAssertEqual(found.next(after: "gpt-6-sol", by: 1), "gpt-6-astra")
        XCTAssertEqual(found.next(after: "GPT-6", by: 1), "GPT-6", "the last row is the name as typed")
        XCTAssertEqual(found.next(after: "gpt-6-sol", by: -1), "gpt-6-sol")
        XCTAssertEqual(rows("o5").start(search: "o5"), "o5")
        XCTAssertEqual(rows("new-model").start(search: "new-model"), "new-model")
        XCTAssertEqual(rows("").next(after: nil, by: 1), "")
    }

    func test_eachFormAsksWithItsOwnKeyAndAddress() async {
        let client = makeClient()
        client.interceptTeams { if case .accounts = $0 { Self.accounts } else { nil } }
        let store = TeamsStore(client: client)
        await store.load()
        XCTAssertEqual(store.draftQuestion, .known(["gpt"]))
        store.draftModel = "gpt"
        store.draftKind = "key:openai"
        XCTAssertEqual(store.draftModel, "", "a model belongs to the provider it was chosen for")
        XCTAssertNil(store.draftQuestion)
        store.draftKey = " k "
        XCTAssertEqual(store.draftQuestion, .key(provider: "http", baseURL: "https://api.openai.com/v1", key: "k"))
        store.draftKey = ""
        store.draftKind = "key:ollama"
        XCTAssertEqual(store.draftQuestion, .key(provider: "http", baseURL: "http://localhost:11434/v1", key: ""))
        XCTAssertNil(store.keyQuestion)
        store.key = "sk-1"
        XCTAssertEqual(store.keyQuestion, .key(provider: "http", baseURL: "https://api.openai.com/v1", key: "sk-1"))
        XCTAssertEqual(store.question(for: ""), .settings)
        XCTAssertEqual(store.question(for: "a"), .known(["gpt"]))
        XCTAssertEqual(store.question(for: "b"), .account("b"))
    }
}

private final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [String] = []
    var keys: [String] { lock.withLock { all } }
    func add(_ key: String) -> Int { lock.withLock { all.append(key); return all.count } }
}
