import XCTest
@testable import HeronCore

final class TeamsTests: XCTestCase {
    func test_eachRequestNamesItsRouteAndBody() throws {
        let start = TeamRequest.start(goal: "Add tests", [.agent("mango"), .heron], TeamRoles(lead: 1, builder: 0, reviewer: 1, researcher: 1)).wire
        XCTAssertEqual(start.method, "POST")
        XCTAssertEqual(start.path, "/teams")
        XCTAssertEqual(start.body, .object([
            "goal": .string("Add tests"),
            "members": .array([.object(["agent": .string("mango")]), .object(["account": .string("settings")])]),
            "roles": .object(["lead": .number(1), "builder": .number(0), "reviewer": .number(1), "researcher": .number(1)])
        ]))
        guard case .object(let copied)? = TeamRequest.start(goal: "Add tests", [.heron], nil, copy: TeamCopy(folder: "/work/site")).wire.body else { return XCTFail("a start is an object") }
        XCTAssertEqual(copied["copy"], .bool(true))
        XCTAssertEqual(copied["folder"], .string("/work/site"))
        XCTAssertEqual(TeamRequest.signInCode("work", "abc").wire.path, "/accounts/work/login/code")
        XCTAssertEqual(TeamRequest.providerSignIn("claude-cli").wire.path, "/providers/claude-cli/login")
        XCTAssertEqual(TeamRequest.providerSignInCode("claude-cli", "abc").wire.path, "/providers/claude-cli/login/code")
        XCTAssertEqual(TeamRequest.cancelProviderSignIn("codex-cli").wire.method, "DELETE")
        XCTAssertEqual(TeamRequest.removeAccount("a/b").wire.path, "/accounts/a%2Fb")
        let keyless = TeamRequest.addAccount(ModelAccountDraft(name: "Work", provider: "claude-cli", model: "")).wire.body
        guard case .object(let fields)? = keyless else { return XCTFail("a draft is an object") }
        XCTAssertNil(fields["key"], "no key typed, so none is sent")
        let connect = TeamRequest.connectKey("k", provider: "openai", model: "").wire
        XCTAssertEqual(connect.path, "/accounts/key")
        XCTAssertEqual(connect.body, .object(["key": .string("k"), "provider": .string("openai"), "model": .string("")]))
        let menu = TeamRequest.offeredModels(provider: "http", baseURL: "https://api.openai.com/v1", key: "").wire
        XCTAssertEqual(menu.path, "/accounts/models")
        XCTAssertEqual(menu.body, .object(["provider": .string("http"), "base_url": .string("https://api.openai.com/v1"), "key": .string("")]))
    }

    func test_aPlanSaysWhyABotSuitsARole() async throws {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: Date(timeIntervalSince1970: 1_795_003_200))
        client.interceptTeams { _ in
            Data(#"{"members":[{"name":"ChatGPT","agent":null,"account":"a","account_name":"ChatGPT","model":"gpt","strengths":[{"skill":"building","value":0.9,"evidence":[{"test":"Bench","score":68.5,"source":"https://example.com","stands_in":"gpt-old"},{"test":"Heron's check","score":90.0,"source":"","stands_in":null}]}]},{"name":"Gemini","agent":null,"account":"b","account_name":"Gemini","model":"gem","strengths":[]}],"roles":{"lead":1,"builder":0,"reviewer":1,"researcher":1},"benchmarks_read":"2026-12-21"}"#.utf8)
        }
        let plan = try await client.planTeam([.account("a"), .account("b")])
        XCTAssertEqual(plan.roles?[.builder], 0)
        XCTAssertEqual(plan.reason(for: .builder, at: 0), "68.5 on Bench (the score of gpt-old, the model before it), 90 on Heron's check")
        XCTAssertTrue(plan.reason(for: .lead, at: 1).hasPrefix("No published score"))
    }

    func test_aTeamAndItsAccountsDecode() async throws {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: Date(timeIntervalSince1970: 1_795_003_200))
        client.interceptTeams { request in
            if case .team = request {
                return Data(#"{"session_id":"s1","title":"Dark mode","status":"working","busy":true,"turn":1,"members":[{"name":"Maker","agent":null,"roles":["lead","builder"],"model":"gpt","account":"a","account_name":"ChatGPT","standing_in":false},{"name":"Gem","agent":null,"roles":["reviewer","researcher"],"model":"","account":"b","account_name":"Gemini","standing_in":true}],"tasks":[{"id":1,"title":"Styles","owner":"Maker","state":"done","after":[],"review":true,"reopened":0},{"id":2,"title":"Check","owner":"Gem","state":"open","after":[1],"review":false,"reopened":0}]}"#.utf8)
            }
            return Data(#"{"accounts":[{"id":"a","name":"ChatGPT","provider":"codex-cli","provider_name":"Codex","model":"","base_url":"","separate_login":false,"has_key":false,"cli":true,"blocked":null,"limited_until":1795003200,"trouble":"is signed out"}],"presets":[{"id":"openai","name":"OpenAI","provider":"http","base_url":"https://api.openai.com/v1","key_page":"https://platform.openai.com/api-keys"}],"clis":[{"id":"codex-cli","name":"Codex","installed":true,"experimental":false,"separate_login":true,"sign_in":[{"id":"chatgpt","label":"ChatGPT"}],"login_command":"codex login","models":["gpt"]}]}"#.utf8)
        }
        let team = try await client.team(id: "s1")
        XCTAssertEqual(team.members[0].line, "lead and builder · gpt")
        XCTAssertEqual(team.members[1].line, "reviewer and researcher · Gemini (standing in)")
        XCTAssertEqual(team.openTasks, 1)
        let accounts = try await client.modelAccounts()
        XCTAssertEqual(accounts.accounts[0].limitedUntil, 1_795_003_200)
        XCTAssertEqual(accounts.accounts[0].trouble, "is signed out")
        XCTAssertEqual(accounts.clis[0].signIn, [ModelAccounts.SignInMethod(id: "chatgpt", label: "ChatGPT")])
        XCTAssertEqual(accounts.presets[0].keyPage, "https://platform.openai.com/api-keys")
    }

    func test_aTeamChatKeepsEachBotsPostApart() throws {
        let posts = #"[{"role":"user","content":"Go"},{"role":"assistant","content":"**Maker** · lead"},{"role":"assistant","content":"**Gem** · reviewer"}]"#
        func transcript(team: String) throws -> SessionDetail {
            try CoreWire.session(Data(#"{"id":"s1","title":"T","messages":\#(posts),"busy":false,"interrupted":false\#(team)}"#.utf8))
        }
        let team = try transcript(team: #","team":true"#)
        XCTAssertTrue(team.isTeam)
        XCTAssertEqual(team.messages.count, 3)
        let own = try transcript(team: "")
        XCTAssertFalse(own.isTeam)
        XCTAssertEqual(own.messages.count, 2, "one reply split by tool calls still reads as one message")
    }

    func test_teamEventsDecode() throws {
        func kind(_ json: String) throws -> CoreEvent.Kind? { try CoreWire.envelope(Data(json.utf8)).event?.kind }
        XCTAssertEqual(try kind(#"{"seq":1,"type":"team_turn","bot":"Gem","roles":["reviewer"],"model":"g","account":"b","task":1,"reviewing":true}"#), .teamTurn(bot: "Gem"))
        XCTAssertEqual(try kind(#"{"seq":2,"type":"team_message","text":"Hi"}"#), .teamMessage("Hi"))
        XCTAssertEqual(try kind(#"{"seq":3,"type":"team_tasks","tasks":[]}"#), .teamTasks)
        guard case .approval(let request)? = try kind(#"{"seq":4,"type":"approval","id":"a","tool":"shell","summary":"Run ls","risk":"exec","bot":"Gem"}"#) else { return XCTFail("an approval") }
        XCTAssertEqual(request.reason, "Gem is asking.")
    }
}
