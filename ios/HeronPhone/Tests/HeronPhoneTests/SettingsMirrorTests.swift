import Foundation
import Testing
@testable import HeronPhone

struct SettingsMirrorTests {
    @Test func onlyAShorterTimeDeletesMoreConversations() {
        var general = ComputerSettings.General(conversationsExpireAfterDays: 0, readRepliesAloud: false, autoMemory: true)
        #expect(general.deletesMore(after: 90))
        #expect(!general.deletesMore(after: 0))
        general.conversationsExpireAfterDays = 30
        #expect(general.deletesMore(after: 7))
        #expect(!general.deletesMore(after: 30))
        #expect(!general.deletesMore(after: 90))
        #expect(!general.deletesMore(after: 0))
    }

    @Test func decodesComputerSettingsFromSnakeCaseJSON() throws {
        let json = """
        {
          "persona": {
            "name": "River",
            "text": "Direct and concise.",
            "is_default": false,
            "max": 2000
          },
          "general": {
            "conversations_expire_after_days": 30,
            "read_replies_aloud": true,
            "auto_memory": false
          },
          "usage": {
            "today_tokens": 1200,
            "month_tokens": 45000,
            "daily_limit": 100000,
            "monthly_limit": 1000000,
            "level": "Normal",
            "days": [
              { "day": "2026-12-26", "tokens": 1200 }
            ],
            "models": [
              { "model": "claude-sonnet-4-6", "tokens": 45000 }
            ],
            "spending": {
              "today": 0.12,
              "month": 3.45,
              "day_limit": 5.0,
              "month_limit": null
            }
          }
        }
        """
        let decoded = try Wire.decode(ComputerSettings.self, Data(json.utf8))
        #expect(decoded.persona.name == "River")
        #expect(decoded.persona.text == "Direct and concise.")
        #expect(decoded.persona.isDefault == false)
        #expect(decoded.persona.max == 2000)
        #expect(decoded.general.conversationsExpireAfterDays == 30)
        #expect(decoded.general.readRepliesAloud == true)
        #expect(decoded.general.autoMemory == false)
        #expect(decoded.usage.todayTokens == 1200)
        #expect(decoded.usage.monthTokens == 45000)
        #expect(decoded.usage.days.count == 1)
        #expect(decoded.usage.models.first?.model == "claude-sonnet-4-6")
        #expect(decoded.usage.spending.dayLimit == 5.0)
        #expect(decoded.usage.spending.monthLimit == nil)
        #expect(decoded.usage.spending.todayEstimate == 0.12.formatted(.currency(code: "USD")) + " (priced only)")
        #expect(decoded.usage.spending.monthEstimate == 3.45.formatted(.currency(code: "USD")) + " (priced only)")
    }

    @Test func unpricedCallsQualifyOnlyAffectedSpendingEstimates() throws {
        let json = #"{"today":0.0,"today_unpriced_calls":1,"month":2.25,"unpriced_calls":2}"#
        let amount = try Wire.decode(ComputerSettings.Usage.Spending.self, Data(json.utf8))
        #expect(amount.todayEstimate == "Cost unknown")
        #expect(amount.monthEstimate == 2.25.formatted(.currency(code: "USD")) + " (partial)")
        let free = #"{"today":0.0,"today_unpriced_calls":0,"month":0.0,"unpriced_calls":1}"#
        let other = try Wire.decode(ComputerSettings.Usage.Spending.self, Data(free.utf8))
        #expect(other.todayEstimate == 0.0.formatted(.currency(code: "USD")))
        #expect(other.monthEstimate == "Cost unknown")
    }

    @Test func decodesTheReplacementModelAndItsLocalRate() throws {
        let json = """
        {"today":0,"month":0,"model_changes":[{"requested":"first","reported":"second","billable":"second",
         "input_per_million":3,"output_per_million":9,"owner_price":true}]}
        """
        let spending = try Wire.decode(ComputerSettings.Usage.Spending.self, Data(json.utf8))
        let change = try #require(spending.modelChanges?.first)
        #expect(change.summary.contains("first"))
        #expect(change.summary.contains("second"))
        #expect(change.quote.contains("US$3"))
        #expect(change.quote.contains("US$9"))
        #expect(change.ownerPrice)
    }

    @Test func aSubcentLimitIsNeverPresentedAsZero() {
        typealias Spending = ComputerSettings.Usage.Spending
        #expect(Spending.currency(0.004) == "Less than one US cent")
        #expect(Spending.currency(0.0) == 0.0.formatted(.currency(code: "USD")))
        #expect(Spending.currency(0.01) == 0.01.formatted(.currency(code: "USD")))
    }

    @Test func encodesOnlySafePatchFieldsInSnakeCase() throws {
        let patch = ComputerSettingsPatch(
            name: "Heron",
            conversationsExpireAfterDays: 7,
            readRepliesAloud: true
        )
        let data = try JSONEncoder().encode(patch)
        let obj = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(obj["name"] as? String == "Heron")
        #expect(obj["conversations_expire_after_days"] as? Int == 7)
        #expect(obj["read_replies_aloud"] as? Bool == true)
        #expect(obj["personality"] == nil)
        #expect(obj["reset_personality"] == nil)
        #expect(obj["auto_memory"] == nil)
        #expect(obj["phone_may_allow"] == nil)
        #expect(obj["api_key"] == nil)
        #expect(obj["mode"] == nil)
    }

    @Test func demoLinkReadsAndUpdatesSafeSettings() async throws {
        let demo = DemoLink()
        let initial = try await demo.computerSettings()
        #expect(initial.persona.name == "Heron")
        #expect(initial.general.conversationsExpireAfterDays == 0)

        let updated = try await demo.saveComputerSettings(
            ComputerSettingsPatch(
                name: "Kestrel",
                personality: "Short and friendly.",
                conversationsExpireAfterDays: 90,
                readRepliesAloud: true,
                autoMemory: false
            )
        )
        #expect(updated.persona.name == "Kestrel")
        #expect(updated.persona.text == "Short and friendly.")
        #expect(updated.persona.isDefault == false)
        #expect(updated.general.conversationsExpireAfterDays == 90)
        #expect(updated.general.readRepliesAloud == true)
        #expect(updated.general.autoMemory == false)

        let reset = try await demo.saveComputerSettings(ComputerSettingsPatch(resetPersonality: true))
        #expect(reset.persona.isDefault == true)
    }

    @MainActor
    @Test func phoneModelLoadsAndSavesComputerSettingsInDemoMode() async {
        let model = PhoneModel(vault: MemoryVault())
        model.choose(PhoneModel.demoID)

        await model.loadComputerSettings()
        #expect(model.computerSettings?.persona.name == "Heron")

        let ok = await model.saveComputerSettings(ComputerSettingsPatch(name: "Egret", conversationsExpireAfterDays: 30))
        #expect(ok)
        #expect(model.computerSettings?.persona.name == "Egret")
        #expect(model.computerSettings?.general.conversationsExpireAfterDays == 30)

        // Switching computer clears cached settings.
        model.choose(PhoneModel.demoID)
        #expect(model.computerSettings == nil)
    }
}
