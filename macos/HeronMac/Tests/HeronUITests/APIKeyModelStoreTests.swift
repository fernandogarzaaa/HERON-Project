import XCTest
import HeronCore
@testable import HeronUI

/// Settings › AI accounts › API key against the `PreviewCoreClient` stub.
@MainActor
final class APIKeyModelStoreTests: XCTestCase {
    private func makeStore() async throws -> (PreviewCoreClient, SettingsStore, APIKeyModelStore) {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"))
        try await client.acceptRiskNotice(version: 3)
        let settings = SettingsStore(client: client)
        await settings.load()
        return (client, settings, APIKeyModelStore(settings: settings))
    }

    func testProvidersAreMatchedByTheirEndpointHost() {
        XCTAssertEqual(APIKeyProvider.matching(baseURL: "https://api.openai.com/v1"), .openAI)
        XCTAssertEqual(APIKeyProvider.matching(baseURL: "https://API.anthropic.com/v1/"), .anthropic)
        XCTAssertNil(APIKeyProvider.matching(baseURL: "https://openrouter.ai/api/v1"))
        XCTAssertNil(APIKeyProvider.matching(baseURL: "demo"))
        XCTAssertNil(APIKeyProvider.matching(baseURL: "https://api.openai.com.evil.example/v1"))
        XCTAssertEqual(APIKeyProvider.openAI.defaultModel, "gpt-5.5")
        XCTAssertEqual(APIKeyProvider.anthropic.defaultModel, "claude-sonnet-5-5")
    }

    func testAFreshCoreShowsNotSetAndOffersNothingToUse() async throws {
        let (_, _, store) = try await makeStore()
        XCTAssertEqual(store.provider, .openAI, "OpenRouter isn't one of the two, so the picker starts on OpenAI")
        XCTAssertEqual(store.keyStatus, .notSet)
        XCTAssertEqual(store.keyStatus.tag, "Not set")
        XCTAssertFalse(store.isActive, "the CLI is in use")
        XCTAssertFalse(store.canSave)
        XCTAssertFalse(store.canUse)
        XCTAssertFalse(store.canRemove)
        XCTAssertNil(store.question, "no key, so nobody is asked for models")
    }

    func testTheModelMenuAsksWithTheTypedKeyThenTheSavedOne() async throws {
        let (_, _, store) = try await makeStore()
        store.keyDraft = " sk-openai "
        XCTAssertEqual(store.question, .key(provider: "http", baseURL: "https://api.openai.com/v1", key: "sk-openai"))
        XCTAssertFalse(store.loadsModels, "other companies' keys begin like this too, so the owner asks for the list")
        store.keyDraft = "sk-proj-openai"
        XCTAssertTrue(store.loadsModels)
        await store.save()
        XCTAssertEqual(store.question, .key(provider: "http", baseURL: "https://api.openai.com/v1", key: ""))
        XCTAssertTrue(store.loadsModels)
        store.pick(.anthropic)
        XCTAssertNil(store.question, "the OpenAI key is not used to ask Anthropic")
    }

    func testSavingAKeySendsItOnceClearsTheFieldAndKeepsTheCLIInUse() async throws {
        let (client, settings, store) = try await makeStore()
        store.pick(.anthropic)
        store.keyDraft = "  sk-ant-secret  "
        XCTAssertTrue(store.canSave)
        await store.save()
        XCTAssertEqual(store.keyDraft, "", "the typed key is not kept once it is sent")
        XCTAssertNil(store.error)
        XCTAssertEqual(client.apiKeyModelSaves, [PreviewAPIKeySave(baseURL: "https://api.anthropic.com/v1", model: "claude-sonnet-5-5",
                                                                   sentKey: true, use: false, resetEndpointModels: true)])
        XCTAssertEqual(store.keyStatus, .saved)
        XCTAssertEqual(store.keyStatus.tag, "Saved")
        XCTAssertFalse(store.isActive, "Save alone does not switch away from the CLI")
        XCTAssertEqual(settings.activeCLIProvider?.id, "claude-cli")
        XCTAssertTrue(store.canUse)
        XCTAssertTrue(store.canRemove)
        XCTAssertFalse(String(describing: settings.settings as Any).contains("sk-ant-secret"), "the core never sends the key back")
    }

    func testUseMakesTheAPIKeyTheProviderInUseAndTheCLIRowsLetGo() async throws {
        let (_, settings, store) = try await makeStore()
        store.keyDraft = "sk-openai"
        store.modelDraft = "  gpt-5.5-mini "
        XCTAssertTrue(store.canUse, "a typed key is enough to use it")
        await store.use()
        XCTAssertTrue(store.isActive)
        XCTAssertEqual(settings.settings?.provider, "http")
        XCTAssertEqual(settings.settings?.baseURL, "https://api.openai.com/v1")
        XCTAssertEqual(settings.settings?.model, "gpt-5.5-mini", "the model is saved trimmed")
        XCTAssertNil(settings.activeCLIProvider, "no CLI row says In use any more")
        XCTAssertTrue(settings.providers.allSatisfy { !$0.isActive })
        XCTAssertFalse(store.canUse)
        XCTAssertEqual(store.notice, "Saved. Heron uses OpenAI now.")
        XCTAssertEqual(store.modelDraft, "gpt-5.5-mini", "the field shows what was saved")
    }

    func testTheOtherProviderSaysNotSetUntilItHasItsOwnKey() async throws {
        let (_, _, store) = try await makeStore()
        store.keyDraft = "sk-openai"
        await store.use()
        store.pick(.anthropic)
        XCTAssertEqual(store.keyStatus, .savedForOtherEndpoint)
        XCTAssertEqual(store.keyStatus.tag, "Not set")
        XCTAssertFalse(store.isActive)
        XCTAssertFalse(store.canUse, "the OpenAI key is not sent to Anthropic")
        XCTAssertEqual(store.modelDraft, "", "an empty field means the provider's default")
        store.pick(.openAI)
        XCTAssertEqual(store.keyStatus, .saved)
        XCTAssertTrue(store.isActive)
    }

    func testChangingOnlyTheModelOfASavedKeyLeavesTheKeyOut() async throws {
        let (client, _, store) = try await makeStore()
        store.keyDraft = "sk-openai"
        await store.use()
        XCTAssertFalse(store.canSave, "nothing changed")
        store.modelDraft = "gpt-5.5-pro"
        XCTAssertTrue(store.canSave)
        await store.save()
        XCTAssertEqual(client.apiKeyModelSaves.last, PreviewAPIKeySave(baseURL: "https://api.openai.com/v1", model: "gpt-5.5-pro",
                                                                       sentKey: false, use: true, resetEndpointModels: false))
        XCTAssertTrue(store.isActive, "saving the provider in use keeps it in use")
    }

    func testRemoveDeletesTheSavedKey() async throws {
        let (_, settings, store) = try await makeStore()
        store.keyDraft = "sk-openai"
        await store.save()
        XCTAssertEqual(store.keyStatus, .saved)
        await store.remove()
        XCTAssertEqual(settings.settings?.keySource, "none")
        XCTAssertEqual(store.keyStatus, .notSet)
        XCTAssertFalse(store.canRemove)
        XCTAssertEqual(store.notice, "Key removed.")
    }

    func testPickingAnotherProviderDropsTheTypedKey() async throws {
        let (_, _, store) = try await makeStore()
        store.keyDraft = "sk-meant-for-openai"
        store.pick(.anthropic)
        XCTAssertEqual(store.keyDraft, "", "a key typed for one provider is never sent to the other")
    }

    func testTheSectionLoadsTheSavedEndpoint() async throws {
        let (_, settings, first) = try await makeStore()
        first.pick(.anthropic)
        first.keyDraft = "sk-ant"
        first.modelDraft = "claude-opus-5-5"
        await first.use()
        // A new section (Settings opened again) starts on what the core has, with an empty key field.
        let again = APIKeyModelStore(settings: settings)
        XCTAssertEqual(again.provider, .anthropic)
        XCTAssertEqual(again.modelDraft, "claude-opus-5-5")
        XCTAssertEqual(again.keyDraft, "")
        XCTAssertTrue(again.isActive)
    }
}
