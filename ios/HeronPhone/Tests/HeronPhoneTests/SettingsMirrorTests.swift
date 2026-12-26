import Foundation
import Testing
@testable import HeronPhone

struct SettingsMirrorTests {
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
