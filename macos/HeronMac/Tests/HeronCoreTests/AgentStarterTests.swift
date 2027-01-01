import XCTest
@testable import HeronCore

final class AgentStarterTests: XCTestCase {
    private func decode(_ json: String) throws -> AgentStarter {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(AgentStarter.self, from: Data(json.utf8))
    }

    func testLegacyStarterJSONDecodesWithSafeDefaults() throws {
        let starter = try decode(#"{"id":"reviewer","title":"Careful reviewer","personality":"Kind.","expertise":["code review","security"],"instructions":"Check the result."}"#)
        XCTAssertEqual(starter.id, "reviewer")
        XCTAssertEqual(starter.title, "Careful reviewer")
        XCTAssertNil(starter.defaultName)
        XCTAssertNil(starter.look)
        XCTAssertEqual(starter.skills, [])
        XCTAssertEqual(starter.suggestedApps, [])
        XCTAssertEqual(starter.suggestedRules, [])
        XCTAssertNil(starter.suggestedCeiling)
        XCTAssertNil(starter.suggestedHarness)
        XCTAssertNil(starter.roomStyle)
        XCTAssertNil(starter.safeSuggestedCeiling)
    }

    func testLegacyStarterJSONWithNullTemplateFieldsDecodesCleanly() throws {
        let starter = try decode(#"{"id":"writer","title":"Warm writer","personality":"Warm.","expertise":["writing"],"instructions":"Write plainly.","default_name":null,"look":null,"skills":null,"suggested_apps":null,"suggested_rules":null,"suggested_ceiling":null,"suggested_harness":null,"room_style":null}"#)
        XCTAssertNil(starter.defaultName)
        XCTAssertNil(starter.look)
        XCTAssertEqual(starter.skills, [])
        XCTAssertEqual(starter.suggestedApps, [])
        XCTAssertEqual(starter.suggestedRules, [])
        XCTAssertNil(starter.suggestedCeiling)
        XCTAssertNil(starter.suggestedHarness)
        XCTAssertNil(starter.roomStyle)
    }

    func testExtendedTraderOrchestratorAndBuilderJSONDecodeEveryField() throws {
        let trader = try decode(#"""
        {"id":"trader","title":"Trader Bot","personality":"Careful and numbers-first.","expertise":["market briefs"],"instructions":"Lead with numbers.",
         "default_name":"Vex","look":{"body":"fox","color":"night","outfit":"slate","glasses":"shades","wear":"tie","desk":"books"},
         "skills":["research/brief"],"suggested_apps":["coingecko","coinbase","exa","x-com"],
         "suggested_rules":[{"pattern":"mcp__coinbase__*","verdict":"ask"},{"pattern":"mcp__*__*order*","verdict":"ask"}],
         "suggested_ceiling":"ask","suggested_harness":null,"room_style":"space"}
        """#)
        XCTAssertEqual(trader.defaultName, "Vex")
        XCTAssertEqual(trader.look?.body, "fox")
        XCTAssertEqual(trader.look?.glasses, "shades")
        XCTAssertEqual(trader.skills, ["research/brief"])
        XCTAssertEqual(trader.suggestedApps, ["coingecko", "coinbase", "exa", "x-com"])
        XCTAssertEqual(trader.suggestedRules.map(\.pattern), ["mcp__coinbase__*", "mcp__*__*order*"])
        XCTAssertEqual(trader.suggestedCeiling, "ask")
        XCTAssertEqual(trader.safeSuggestedCeiling, .ask)
        XCTAssertNil(trader.suggestedHarness)
        XCTAssertEqual(trader.roomStyle, "space")

        let orchestrator = try decode(#"""
        {"id":"orchestrator","title":"Orchestrator","personality":"Clear and calm.","expertise":["coordinating teammates"],"instructions":"Route the work.",
         "default_name":"Atlas","look":{"body":"owl","color":"slate","outfit":"cream","hat":"crown"},
         "skills":["product/weekly-update","inbox/plan-day"],"suggested_apps":["linear","notion"],
         "suggested_rules":[{"pattern":"propose_team_bot:*","verdict":"ask"}],
         "suggested_ceiling":"ask","room_style":"lakeside"}
        """#)
        XCTAssertEqual(orchestrator.defaultName, "Atlas")
        XCTAssertEqual(orchestrator.look?.hat, "crown")
        XCTAssertEqual(orchestrator.skills, ["product/weekly-update", "inbox/plan-day"])
        XCTAssertEqual(orchestrator.suggestedApps, ["linear", "notion"])
        XCTAssertEqual(orchestrator.suggestedRules, [AgentStarterRule(pattern: "propose_team_bot:*", verdict: "ask")])
        XCTAssertEqual(orchestrator.roomStyle, "lakeside")

        let builder = try decode(#"""
        {"id":"builder","title":"Dev Bot","personality":"Practical and direct.","expertise":["writing code"],"instructions":"Read the code first.",
         "default_name":"Bolt","look":{"body":"dragon","color":"lagoon","outfit":"clay","hat":"hardhat","mark":"bolt"},
         "skills":["product/write-spec"],"suggested_apps":["github","sentry"],
         "suggested_rules":[{"pattern":"shell:git push*","verdict":"ask"}],
         "suggested_ceiling":"ask","suggested_harness":"claude-code","room_style":"loft"}
        """#)
        XCTAssertEqual(builder.defaultName, "Bolt")
        XCTAssertEqual(builder.look?.body, "dragon")
        XCTAssertEqual(builder.suggestedHarness, "claude-code")
        XCTAssertEqual(builder.roomStyle, "loft")
        XCTAssertEqual(builder.safeSuggestedCeiling, .ask)
    }

    func testSuggestedCeilingClampsToAskOrReadonly() {
        XCTAssertEqual(AgentStarter.clampedCeiling("readonly"), .readonly)
        XCTAssertEqual(AgentStarter.clampedCeiling("ask"), .ask)
        XCTAssertEqual(AgentStarter.clampedCeiling("auto"), .ask)
        XCTAssertEqual(AgentStarter.clampedCeiling("yolo"), .ask)
        XCTAssertEqual(AgentStarter.clampedCeiling("YOLO"), .ask)
        XCTAssertEqual(AgentStarter.clampedCeiling("full"), .ask)
        XCTAssertEqual(AgentStarter.clampedCeiling("allow"), .ask)
        XCTAssertEqual(AgentStarter.clampedCeiling("something_else"), .ask)
        XCTAssertNil(AgentStarter.clampedCeiling(nil))
        XCTAssertNil(AgentStarter.clampedCeiling(""))
    }

    func testSkillsAreAppendedToInstructionsOnce() {
        let starter = AgentStarter(id: "researcher", title: "Research", personality: "Curious.", expertise: ["sources"], instructions: "Look things up.", skills: ["research/brief", "research/compare"])
        XCTAssertEqual(starter.instructionsWithSkills, "Look things up.\n\nRecommended skills: research/brief, research/compare")
        let already = AgentStarter(id: "researcher", title: "Research", personality: "Curious.", expertise: ["sources"], instructions: "Look things up.\n\nRecommended skills: research/brief, research/compare", skills: ["research/brief"])
        XCTAssertEqual(already.instructionsWithSkills, already.instructions)
    }

    func testPrefillLeavesAUserTypedNameAlone() {
        XCTAssertEqual(AgentStarter.prefilledName(current: "", userEdited: false, defaultName: "Vex"), "Vex")
        XCTAssertEqual(AgentStarter.prefilledName(current: "Mango", userEdited: true, defaultName: "Vex"), "Mango")
        XCTAssertEqual(AgentStarter.prefilledName(current: "Bolt", userEdited: false, defaultName: "Atlas"), "Atlas")
        XCTAssertEqual(AgentStarter.prefilledName(current: "Keep", userEdited: false, defaultName: nil), "Keep")
        let renamed = NamedAgent(id: "vex", name: "Rex", callNames: ["Rex"], instructions: "", modeCeiling: .ask)
        XCTAssertEqual(AgentStarter.prefilledName(current: "", userEdited: false, defaultName: "Vex", among: [renamed]), "Vex", "only names count, the core picks the id")
        let again = NamedAgent(id: "agent-0123456789ab", name: "Vex", callNames: [], instructions: "", modeCeiling: .ask)
        XCTAssertEqual(AgentStarter.prefilledName(current: "", userEdited: false, defaultName: "Vex", among: [again]), "Vex 2")
    }
}
