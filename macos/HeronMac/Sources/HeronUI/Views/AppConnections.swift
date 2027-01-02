import SwiftUI
import HeronCore

struct AppConnections: View {
    let model: AppModel
    @Environment(\.heronTheme) private var theme
    @State private var presented = false

    var body: some View {
        HStack(spacing: Spacing.s3) {
            Image(systemName: "square.grid.2x2").foregroundStyle(theme.accent)
            VStack(alignment: .leading, spacing: Spacing.s1) {
                Text("Apps and services").font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
                Text("Connect work apps, customer records, cloud files and developer docs. You can also add an MCP server by address.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button("Browse apps…") { presented = true }
                .buttonStyle(HButtonStyle(.secondary))
                .accessibilityLabel("Browse and manage connected apps")
        }
        .heronCard()
        .sheet(isPresented: $presented, onDismiss: {
            model.plugins.directoryDismissed()
            if model.selection == .plugins { Task { await model.plugins.refreshVisible() } }
        }) {
            AppDirectory(owner: model.plugins)
        }
    }
}

private struct AppDirectory: View {
    @Environment(\.dismiss) private var dismiss
    @State private var store: PluginsStore

    init(owner: PluginsStore) {
        _store = State(initialValue: owner.connectionsDirectory())
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Apps and services").font(HeronFont.large).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
            }
            .padding(Spacing.s4)
            Divider()
            PluginsView(store: store)
        }
        .frame(width: 720, height: 520)
        .onDisappear { store.invalidate() }
    }
}
