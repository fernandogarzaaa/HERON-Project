import SwiftUI
import HeronCore

/// The recipe sheet opened from Schedules: choose, fill, preview the permissions, dry run, import.
struct RecipesView: View {
    let store: RecipesStore
    let onDone: () -> Void
    @Environment(\.heronTheme) private var theme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.s4) {
                Text("Recipes").font(HeronFont.title2).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
                Text(RecipeCopy.intro).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                chooser
                if let preview = store.preview { details(preview) }
                if let message = store.error {
                    Text(message).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("Couldn't use this recipe. \(message)")
                }
                HStack {
                    Spacer()
                    Button("Done", action: onDone).buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
                }
            }
            .padding(Spacing.s6)
        }
        .frame(width: 620, height: 640, alignment: .topLeading)
        .background(theme.surface)
        .task { await store.load() }
    }

    private var chooser: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Start from")
            RowGroup {
                ForEach(Array(store.bundled.enumerated()), id: \.element.id) { i, r in
                    if i > 0 { RowDivider() }
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.name).foregroundStyle(theme.ink)
                            Text(r.description).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        Button("Use") { Task { await store.choose(.bundled(r.id)) } }.buttonStyle(HButtonStyle(.secondary))
                    }
                    .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
                }
            }
            TextField("Or paste a recipe (JSON or TOML)", text: Bindable(store).pastedText, axis: .vertical)
                .lineLimit(3...8).textFieldStyle(.roundedBorder).font(HeronFont.mono)
            Button("Read pasted recipe") { Task { await store.usePasted() } }
                .buttonStyle(HButtonStyle(.secondary)).disabled(store.pastedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    @ViewBuilder private func details(_ p: RecipePreview) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            Text(p.name).font(HeronFont.title3).foregroundStyle(theme.ink)
            Text("Runs: \(p.when)").font(HeronFont.callout).foregroundStyle(theme.ink2)
            ForEach(p.placeholders) { ph in
                VStack(alignment: .leading, spacing: 2) {
                    Text(ph.label.isEmpty ? ph.name : ph.label).font(HeronFont.subLabel).foregroundStyle(theme.ink3)
                    TextField(ph.example ?? ph.name, text: Binding(get: { store.values[ph.name] ?? "" }, set: { store.values[ph.name] = $0 }))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { Task { await store.refreshPreview() } }
                }
            }
            if !p.missing.isEmpty {
                Button("Check what it needs") { Task { await store.refreshPreview() } }.buttonStyle(HButtonStyle(.secondary))
            }
            if let error = p.error { Text(error).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true) }
            if let needs = p.needs {
                SectionLabel("What it needs")
                Text(RecipeCopy.grants).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                RowGroup {
                    ForEach(Array(needs.enumerated()), id: \.offset) { i, need in
                        if i > 0 { RowDivider() }
                        HStack {
                            Text(need.tool).font(HeronFont.mono).foregroundStyle(theme.ink)
                            Text(need.sentence).foregroundStyle(theme.ink2)
                            Spacer()
                            if need.perCall { HTag(RecipeNeed.perCallTag, tone: .waiting) }
                            if need.waits { HTag("waits for you", tone: .waiting) }
                        }
                        .padding(.horizontal, Spacing.s4).padding(.vertical, 8)
                    }
                }
                if p.usesModel == true { Text("Some steps call the AI model, which uses tokens.").font(HeronFont.callout).foregroundStyle(theme.ink2) }
            }
            if let outline = p.outline {
                Text(outline).font(HeronFont.mono).foregroundStyle(theme.ink2).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Spacing.s2) {
                Button("Dry run") { Task { await store.runDry() } }.buttonStyle(HButtonStyle(.secondary)).disabled(!store.canDryRun)
                Button("Import, turned off") { Task { await store.importRecipe() } }.buttonStyle(HButtonStyle(.primary)).disabled(!store.canImport)
            }
            if let dry = store.dryRun {
                SectionLabel("Dry run: \(dry.status)")
                ForEach(Array(dry.steps.enumerated()), id: \.offset) { _, s in
                    Text("\(s.id): \(s.output)").font(HeronFont.mono).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                }
                if let e = dry.error { Text(e).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true) }
            }
            if store.importedID != nil {
                Text(RecipeCopy.imported(p.name)).foregroundStyle(theme.ok).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
