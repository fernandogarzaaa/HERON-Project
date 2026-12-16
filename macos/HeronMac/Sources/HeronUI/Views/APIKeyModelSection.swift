import SwiftUI
import HeronCore

/// Settings › Model › API key: OpenAI or Anthropic on the user's own API key.
///
/// The key field is write-only. It starts empty every time, the saved key is never read back (the core does not send
/// it), and the section shows only "Saved" or "Not set". The key is sent to the core, which keeps it in its secret store.
struct APIKeyModelSection: View {
    @Bindable var model: AppModel
    @State private var store: APIKeyModelStore
    @FocusState private var keyFocused: Bool
    @Environment(\.heronTheme) private var theme

    init(model: AppModel) {
        self.model = model
        _store = State(initialValue: APIKeyModelStore(settings: model.settings))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            HStack(spacing: Spacing.s2) {
                SectionLabel("API key")
                if store.isActive { HTag("In use", tone: .accent) }
            }
            RowGroup {
                VStack(alignment: .leading, spacing: Spacing.s3) {
                    Picker("Provider", selection: Binding(get: { store.provider }, set: { store.pick($0) })) {
                        ForEach(APIKeyProvider.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 280)
                    .accessibilityLabel("API key provider")

                    VStack(alignment: .leading, spacing: Spacing.s1) {
                        HStack(spacing: Spacing.s2) {
                            Text("\(store.provider.title) key").font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
                            switch store.keyStatus {
                            case .saved, .environment: HTag(store.keyStatus.tag, tone: .ok, symbol: "checkmark")
                            case .savedForOtherEndpoint, .notSet: HTag(store.keyStatus.tag, tone: .neutral)
                            }
                        }
                        HStack(spacing: Spacing.s2) {
                            SecureField(store.provider.keyPlaceholder, text: $store.keyDraft)
                                .textFieldStyle(.roundedBorder).frame(maxWidth: 360)
                                .focused($keyFocused)
                                .onSubmit { if store.canSave { Task { await store.save(); await model.refreshState() } } }
                                .accessibilityLabel("\(store.provider.title) API key")
                            if store.canRemove {
                                Button("Remove") { Task { await store.remove(); await model.refreshState() } }
                                    .buttonStyle(HButtonStyle(.secondary))
                                    .accessibilityLabel("Remove the saved API key")
                            }
                        }
                        Text(keyLine).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                    }

                    VStack(alignment: .leading, spacing: Spacing.s1) {
                        Text("Model").font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
                        TextField(store.provider.defaultModel, text: $store.modelDraft)
                            .textFieldStyle(.roundedBorder).frame(maxWidth: 360)
                            .accessibilityLabel("Model for \(store.provider.title)")
                        Text("The model name as \(store.provider.title) writes it. Leave it empty for \(store.provider.defaultModel).")
                            .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(spacing: Spacing.s2) {
                        Button("Save") { Task { await store.save(); await model.refreshState() } }
                            .buttonStyle(HButtonStyle(.secondary)).disabled(!store.canSave)
                        if !store.isActive {
                            Button("Use") { Task { await store.use(); await model.refreshState() } }
                                .buttonStyle(HButtonStyle(.primary)).disabled(!store.canUse)
                                .accessibilityLabel("Use \(store.provider.title) for chat")
                        }
                        if store.isSaving { ProgressView().controlSize(.small) }
                        if let notice = store.notice, store.error == nil {
                            Text(notice).font(HeronFont.callout).foregroundStyle(theme.ink2)
                        }
                    }
                    if let error = store.error {
                        Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(Spacing.s4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityElement(children: .contain)
        .onAppear {
            store.syncFromSettings()
            focusIfAsked()
        }
        .onChange(of: model.settings.settings?.baseURL) { _, _ in if !store.isSaving { store.syncFromSettings() } }
        .onChange(of: model.focusAPIKeySection) { _, _ in focusIfAsked() }
    }

    private var keyLine: String {
        switch store.keyStatus {
        case .saved: "Saved in Heron's secret store. It's never shown again; type a new one to replace it."
        case .environment: "Heron is using a key from its environment, which wins over a saved one."
        case .savedForOtherEndpoint: "The saved key is for another endpoint. Saving one here replaces it."
        case .notSet: "Paste a key from your \(store.provider.title) account. Heron keeps it in its secret store, and tools can't read it."
        }
    }

    /// First run's "Use an API key instead" lands here, with the key field ready.
    private func focusIfAsked() {
        guard model.focusAPIKeySection else { return }
        model.focusAPIKeySection = false
        keyFocused = true
    }
}
