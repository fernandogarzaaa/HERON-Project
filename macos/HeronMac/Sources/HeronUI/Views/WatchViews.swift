import SwiftUI
import HeronText
import HeronCore

struct WatchSettingsView: View {
    let watch: WatchStore
    @Environment(\.heronTheme) private var theme
    @State private var confirmsForget = false
    @State private var newApp = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Apps to leave out")
            if let settings = watch.settings {
                excluded(settings.exclude).disabled(watch.saving)
                SectionLabel("Earlier app and window activity")
                Text("Heron no longer records app use, screen text or typing in the background. This Mac has \(settings.held) saved \(settings.held == 1 ? "visit" : "visits"). Heron deletes each visit after \(settings.retentionDays) days.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            if let error = watch.error {
                Text(error).font(HeronFont.callout).foregroundStyle(theme.danger)
                Button(words: "Reload") { Task { await watch.load() } }.disabled(watch.saving)
            }
            Button("Forget earlier activity…") { confirmsForget = true }
                .buttonStyle(HButtonStyle(.danger)).disabled(watch.saving)
        }
        .task { await watch.load() }
        .confirmationDialog("Forget earlier app and window activity?", isPresented: $confirmsForget) {
            Button("Forget earlier activity", role: .destructive) { Task { await watch.forget() } }
        } message: {
            Text("Heron deletes the visits, any recorded text and the offers based on them. Your conversations and list of excluded apps stay.")
        }
    }

    private func excluded(_ list: [String]) -> some View {
        let id = newApp.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: Spacing.s1) {
            Text("Quick Heron skips selected text in these apps. Show Heron leaves their details out of recordings.")
                .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            ForEach(list, id: \.self) { id in
                HStack {
                    Text(id).foregroundStyle(theme.ink)
                    Button("Remove") { Task { await watch.setExcluded(list.filter { $0 != id }) } }.buttonStyle(HButtonStyle(.link))
                        .accessibilityLabel("Remove \(id)")
                }
            }
            HStack {
                TextField("App to leave out, by its id (com.example.app)", text: $newApp).textFieldStyle(.roundedBorder).frame(maxWidth: 320)
                Button("Add") {
                    Task {
                        await watch.setExcluded(list + [id])
                        if watch.settings?.exclude.contains(id) == true, newApp.trimmingCharacters(in: .whitespacesAndNewlines) == id {
                            newApp = ""
                        }
                    }
                }
                .buttonStyle(HButtonStyle(.secondary)).disabled(id.isEmpty || id.utf8.count > 200 || list.count >= 200 || list.contains { $0.lowercased() == id.lowercased() })
            }
        }
    }
}
