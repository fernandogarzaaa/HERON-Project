import Foundation
import Observation
import HeronCore

/// The API-key providers Settings › AI accounts offers. Both speak the OpenAI chat-completions API the core's HTTP
/// client uses: OpenAI natively, Anthropic through its OpenAI-compatible endpoint.
public enum APIKeyProvider: String, CaseIterable, Identifiable, Sendable {
    case openAI = "openai"
    case anthropic

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .openAI: "OpenAI"
        case .anthropic: "Anthropic"
        }
    }

    /// `[llm] base_url` for this provider.
    public var baseURL: String {
        switch self {
        case .openAI: "https://api.openai.com/v1"
        case .anthropic: "https://api.anthropic.com/v1"
        }
    }

    /// The model used when the field is left empty; also the field's placeholder.
    public var defaultModel: String {
        switch self {
        case .openAI: "gpt-5.5"
        case .anthropic: "claude-sonnet-5-5"
        }
    }

    public var keyPlaceholder: String {
        switch self {
        case .openAI: "sk-…"
        case .anthropic: "sk-ant-…"
        }
    }

    /// How this provider's keys begin, where that names it for certain.
    var keyStarts: [String] {
        switch self {
        case .openAI: ["sk-proj-", "sk-svcacct-"]
        case .anthropic: ["sk-ant-"]
        }
    }

    var host: String {
        switch self {
        case .openAI: "api.openai.com"
        case .anthropic: "api.anthropic.com"
        }
    }

    /// The provider whose endpoint `baseURL` is, by host. Nil for any other endpoint (OpenRouter, a local server, the demo).
    public static func matching(baseURL: String) -> APIKeyProvider? {
        guard let host = URLComponents(string: baseURL.trimmingCharacters(in: .whitespaces))?.host?.lowercased() else { return nil }
        return allCases.first { $0.host == host }
    }
}

/// What the "API key" section says about the key for the provider picked in it. The key is never shown.
public enum APIKeyStatus: Equatable, Sendable {
    /// A key is saved, and the saved endpoint is this provider's.
    case saved
    /// A key comes from the environment (`HERON_API_KEY` or `[llm] api_key_env`): nobody entered one here for
    /// this endpoint. A key saved here is used instead.
    case environment
    /// A key is saved, but for another endpoint. Saving one here replaces it.
    case savedForOtherEndpoint
    case notSet

    public var tag: String {
        switch self {
        case .saved: "Saved"
        case .environment: "From environment"
        case .savedForOtherEndpoint, .notSet: "Not set"
        }
    }
}

/// Settings › AI accounts › API key: pick OpenAI or Anthropic, save a key (write-only), name a model, and use it.
///
/// The key goes to the core in `POST /api/settings` and is kept there, in its secret store (the Keychain on a Mac).
/// This store only holds what is being typed, and clears it once it is sent: never UserDefaults, a file, or a log.
@MainActor
@Observable
public final class APIKeyModelStore {
    public let settings: SettingsStore
    public private(set) var provider: APIKeyProvider = .openAI
    /// The key being typed. Cleared after every save; never read back from the core, which never sends it.
    public var keyDraft = ""
    public var modelDraft = ""
    public private(set) var error: String?
    public private(set) var isSaving = false
    public let models: ModelMenuStore
    /// A short line after a save ("Saved. Heron uses Anthropic now."), cleared when the picker changes.
    public private(set) var notice: String?

    public init(settings: SettingsStore) {
        self.settings = settings
        models = ModelMenuStore(client: settings.client)
        syncFromSettings()
    }

    private var saved: CoreSettings? { settings.settings }

    /// The provider of the endpoint saved in the core, if it is one of these two.
    public var savedProvider: APIKeyProvider? { saved.flatMap { APIKeyProvider.matching(baseURL: $0.baseURL) } }

    /// Picks the saved endpoint's provider and model, as the core has them. Called when Settings loads.
    public func syncFromSettings() {
        if let p = savedProvider {
            provider = p
            modelDraft = Self.draft(for: saved?.model, provider: p)
        } else {
            modelDraft = ""
        }
    }

    public func pick(_ p: APIKeyProvider) {
        guard p != provider else { return }
        provider = p
        keyDraft = ""
        error = nil
        notice = nil
        modelDraft = savedProvider == p ? Self.draft(for: saved?.model, provider: p) : ""
    }

    /// The saved model as the field shows it: empty when it is the provider's default, so the placeholder says it.
    private static func draft(for model: String?, provider: APIKeyProvider) -> String {
        guard let model, model != provider.defaultModel else { return "" }
        return model
    }

    public var keyStatus: APIKeyStatus {
        switch saved?.keySource ?? "none" {
        case "environment": .environment
        case "saved": savedProvider == provider ? .saved : .savedForOtherEndpoint
        default: .notSet
        }
    }

    /// The model this provider is asked for: what was typed, or the provider's default.
    public var effectiveModel: String {
        let typed = modelDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        return typed.isEmpty ? provider.defaultModel : typed
    }

    /// Whose models the menu lists: the typed key's, or the saved one's. Nil until there is a key.
    public var question: ModelQuestion? {
        guard typedKey != nil || hasKeyForProvider else { return nil }
        return .key(provider: "http", baseURL: provider.baseURL, key: typedKey ?? "")
    }

    /// A key found in the environment, or a typed one that does not name its provider, is used only when the owner
    /// asks for the list.
    public var loadsModels: Bool {
        guard let typedKey else { return keyStatus == .saved }
        return provider.keyStarts.contains { typedKey.hasPrefix($0) }
    }

    /// True when chat runs on this provider's API key: the provider is `http` and the endpoint is this one.
    public var isActive: Bool { saved?.provider == "http" && savedProvider == provider }

    private var hasKeyForProvider: Bool { keyStatus == .saved || keyStatus == .environment }
    private var typedKey: String? {
        let key = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : key
    }

    /// Save is offered once there is a key to send, or a new model for a key already saved here.
    public var canSave: Bool {
        guard !isSaving else { return false }
        if typedKey != nil { return true }
        return hasKeyForProvider && savedProvider == provider && effectiveModel != saved?.model
    }

    /// Use is offered when this provider has a key (saved, from the environment, or typed) and isn't in use yet.
    public var canUse: Bool { !isSaving && !isActive && (hasKeyForProvider || typedKey != nil) }

    public var canRemove: Bool { !isSaving && (keyStatus == .saved || keyStatus == .savedForOtherEndpoint) }

    /// Saves the key (when one was typed) and this provider's endpoint and model. The provider in use stays as it is,
    /// unless it already is this one's API key.
    public func save() async { await send(use: isActive) }

    /// Saves like `save`, and makes this provider the one chat uses.
    public func use() async { await send(use: true) }

    public func remove() async {
        isSaving = true
        defer { isSaving = false }
        do {
            try await settings.client.removeAPIKey()
            keyDraft = ""
            error = nil
            notice = "Key removed."
            await settings.load()
        } catch { self.error = describe(error) }
    }

    private func send(use: Bool) async {
        isSaving = true
        defer { isSaving = false }
        let key = typedKey
        // The core keeps one API key, for one endpoint: names saved for another one (OpenRouter's) would not work here.
        let changesEndpoint = savedProvider != provider
        do {
            try await settings.client.saveAPIKeyModel(baseURL: provider.baseURL, model: effectiveModel, apiKey: key,
                                                      use: use, resetEndpointModels: changesEndpoint)
            keyDraft = ""
            error = nil
            notice = use ? "Saved. Heron uses \(provider.title) now." : "Saved."
            await settings.load()
            syncFromSettings()
        } catch {
            // The typed key stays in the field so it can be fixed and sent again; it is never shown.
            self.error = describe(error)
        }
    }
}
