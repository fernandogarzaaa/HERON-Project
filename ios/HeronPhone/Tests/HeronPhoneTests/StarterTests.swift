import XCTest
import HeronAvatar
@testable import HeronPhone

final class StarterTests: XCTestCase {
    func testLegacyStarterJSONDecodesWithSafeDefaults() throws {
        let starter = try Wire.decode(Starter.self, Data(#"{"id":"planner","title":"Calm planner","personality":"Calm and organized.","expertise":["planning"]}"#.utf8))
        XCTAssertEqual(starter.id, "planner")
        XCTAssertEqual(starter.title, "Calm planner")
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
        let json = #"{"id":"writer","title":"Warm writer","personality":"Warm.","expertise":["writing"],"default_name":null,"look":null,"skills":null,"suggested_apps":null,"suggested_rules":null,"suggested_ceiling":null,"suggested_harness":null,"room_style":null}"#
        let starter = try Wire.decode(Starter.self, Data(json.utf8))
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
        let trader = try Wire.decode(Starter.self, Data(#"""
        {"id":"trader","title":"Trader Bot","personality":"Careful and numbers-first.","expertise":["market briefs"],
         "default_name":"Vex","look":{"body":"fox","color":"night","outfit":"slate","glasses":"shades","wear":"tie","desk":"books"},
         "skills":["research/brief"],"suggested_apps":["coingecko","coinbase","exa","x-com"],
         "suggested_rules":[{"pattern":"mcp__coinbase__*","verdict":"ask"},{"pattern":"mcp__*__*order*","verdict":"ask"}],
         "suggested_ceiling":"ask","suggested_harness":null,"room_style":"space"}
        """#.utf8))
        XCTAssertEqual(trader.defaultName, "Vex")
        XCTAssertEqual(trader.look?.body, "fox")
        XCTAssertEqual(trader.look?.glasses, "shades")
        XCTAssertEqual(trader.skills, ["research/brief"])
        XCTAssertEqual(trader.suggestedApps, ["coingecko", "coinbase", "exa", "x-com"])
        XCTAssertEqual(trader.suggestedRules.map(\.pattern), ["mcp__coinbase__*", "mcp__*__*order*"])
        XCTAssertEqual(trader.suggestedCeiling, "ask")
        XCTAssertEqual(trader.safeSuggestedCeiling, "ask")
        XCTAssertNil(trader.suggestedHarness)
        XCTAssertEqual(trader.roomStyle, "space")

        let orchestrator = try Wire.decode(Starter.self, Data(#"""
        {"id":"orchestrator","title":"Orchestrator","personality":"Clear and calm.","expertise":["coordinating teammates"],
         "default_name":"Atlas","look":{"body":"owl","color":"slate","outfit":"cream","hat":"crown"},
         "skills":["product/weekly-update","inbox/plan-day"],"suggested_apps":["linear","notion"],
         "suggested_rules":[{"pattern":"propose_team_bot:*","verdict":"ask"}],
         "suggested_ceiling":"ask","room_style":"lakeside"}
        """#.utf8))
        XCTAssertEqual(orchestrator.defaultName, "Atlas")
        XCTAssertEqual(orchestrator.look?.hat, "crown")
        XCTAssertEqual(orchestrator.skills, ["product/weekly-update", "inbox/plan-day"])
        XCTAssertEqual(orchestrator.roomStyle, "lakeside")

        let builder = try Wire.decode(Starter.self, Data(#"""
        {"id":"builder","title":"Dev Bot","personality":"Practical and direct.","expertise":["writing code"],
         "default_name":"Bolt","look":{"body":"dragon","color":"lagoon","outfit":"clay","hat":"hardhat","mark":"bolt"},
         "skills":["product/write-spec"],"suggested_apps":["github","sentry"],
         "suggested_rules":[{"pattern":"shell:git push*","verdict":"ask"}],
         "suggested_ceiling":"ask","suggested_harness":"claude-code","room_style":"loft"}
        """#.utf8))
        XCTAssertEqual(builder.defaultName, "Bolt")
        XCTAssertEqual(builder.look?.body, "dragon")
        XCTAssertEqual(builder.suggestedHarness, "claude-code")
        XCTAssertEqual(builder.safeSuggestedCeiling, "ask")
    }

    func testPrefillRespectsAUserTypedNameAndCeilingClampsToAskOrReadonly() {
        XCTAssertEqual(Starter.prefilledName(current: "", userEdited: false, defaultName: "Vex", fallback: "Trader Bot"), "Vex")
        XCTAssertEqual(Starter.prefilledName(current: "Mango", userEdited: true, defaultName: "Vex", fallback: "Trader Bot"), "Mango")
        XCTAssertEqual(Starter.prefilledName(current: "", userEdited: false, defaultName: nil, fallback: "Juniper"), "Juniper")
        XCTAssertEqual(Starter.clampedCeiling("readonly"), "readonly")
        XCTAssertEqual(Starter.clampedCeiling("ask"), "ask")
        XCTAssertEqual(Starter.clampedCeiling("auto"), "ask")
        XCTAssertEqual(Starter.clampedCeiling("yolo"), "ask")
        XCTAssertEqual(Starter.clampedCeiling("full"), "ask")
        XCTAssertEqual(Starter.clampedCeiling("allow"), "ask")
        XCTAssertEqual(Starter.clampedCeiling("something_else"), "ask")
        XCTAssertNil(Starter.clampedCeiling(nil))
    }
}
