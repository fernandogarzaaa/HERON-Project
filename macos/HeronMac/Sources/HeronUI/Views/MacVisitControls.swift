import HeronAvatar
import HeronVisit
import SwiftUI
import HeronText

/// Travel, Dress-Up, and Feed on the Mac office stage. The controls stay on the page, not in a new sidebar tab.
struct MacVisitControls: View {
    @Bindable var store: VisitCompanionStore
    @State private var panel: Panel?
    @Environment(\.heronTheme) private var theme

    private enum Panel { case travel, dress, feed }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            HStack(spacing: Spacing.s2) {
                Button { panel = panel == .travel ? nil : .travel } label: { Label("Take it somewhere", systemImage: "airplane") }
                    .buttonStyle(ScenePillStyle(isOn: panel == .travel))
                Button { panel = panel == .dress ? nil : .dress } label: { Label("Dress it up", systemImage: "tshirt") }
                    .buttonStyle(ScenePillStyle(isOn: panel == .dress))
                Button { panel = panel == .feed ? nil : .feed } label: { Label("Feed treat", systemImage: "fork.knife") }
                    .buttonStyle(ScenePillStyle(isOn: panel == .feed))
                // At the lake or in the office the scene says it itself.
                if store.record.visit.kind == .outdoor { Text(store.record.visit.title).font(HeronFont.callout).foregroundStyle(theme.ink2).lineLimit(1) }
                if store.record.fedCount > 0 {
                    Text("Fed \(store.record.fedCount)×").font(HeronFont.callout).foregroundStyle(theme.ink2)
                }
            }
            if let failure = store.failure {
                Text(failure).font(HeronFont.callout).foregroundStyle(theme.danger)
            }
            if panel == .travel { travel }
            if panel == .dress { dress }
            if panel == .feed { feed }
        }
        .disabled(store.isSaving)
        .sceneBar()
    }

    private var travel: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Button(words: "Lake") { Task { await store.travel(.lake) } }
            Text("Mobile Office").font(HeronFont.callout).foregroundStyle(theme.ink2)
            chipRow(VisitCatalog.offices.map(\.id), titles: Dictionary(uniqueKeysWithValues: VisitCatalog.offices.map { ($0.id, $0.name) }), on: store.record.visit.kind == .office ? store.record.visit.id : "") { id in
                Task { await store.travel(VisitPlace(kind: .office, id: id)) }
            }
            Text("Outdoor floors").font(HeronFont.callout).foregroundStyle(theme.ink2)
            chipRow(VisitCatalog.outdoors.map(\.id), titles: Dictionary(uniqueKeysWithValues: VisitCatalog.outdoors.map { ($0.id, $0.name) }), on: store.record.visit.kind == .outdoor ? store.record.visit.id : "") { id in
                Task { await store.travel(VisitPlace(kind: .outdoor, id: id)) }
            }
        }
    }

    private var dress: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            labeled("Hat", AgentLook.hats, store.wardrobe.look.hat) { value in
                var next = store.wardrobe
                next.look.hat = value
                Task { [original = store.wardrobe] in await store.dress(next, from: original) }
            }
            labeled("Glasses", AgentLook.glassesKinds, store.wardrobe.look.glasses) { value in
                var next = store.wardrobe
                next.look.glasses = value
                Task { [original = store.wardrobe] in await store.dress(next, from: original) }
            }
            labeled("Wear", AgentLook.wears, store.wardrobe.look.wear) { value in
                var next = store.wardrobe
                next.look.wear = value
                Task { [original = store.wardrobe] in await store.dress(next, from: original) }
            }
            labeled("Colour", AgentLook.colors, store.wardrobe.look.color) { value in
                var next = store.wardrobe
                next.look.color = value
                Task { [original = store.wardrobe] in await store.dress(next, from: original) }
            }
            HStack {
                ForEach(PBRFinish.allCases, id: \.self) { finish in
                    Button(finish.title) {
                        var next = store.wardrobe
                        next.finish = finish
                        Task { [original = store.wardrobe] in await store.dress(next, from: original) }
                    }
                    .buttonStyle(HButtonStyle(store.wardrobe.finish == finish ? .primary : .secondary))
                }
            }
        }
    }

    private var feed: some View {
        HStack {
            ForEach(VisitTreat.allCases) { treat in
                Button(treat.title) { Task { await store.feed(treat) } }
                    .buttonStyle(HButtonStyle(.secondary))
            }
        }
    }

    private func labeled(_ title: String, _ values: [String], _ on: String, pick: @escaping (String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(HeronFont.callout).foregroundStyle(theme.ink2)
            chipRow(values, titles: Dictionary(uniqueKeysWithValues: values.map { ($0, $0 == "none" ? "None" : $0.capitalized) }), on: on, pick: pick)
        }
    }

    private func chipRow(_ ids: [String], titles: [String: String], on: String, pick: @escaping (String) -> Void) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                ForEach(ids, id: \.self) { id in
                    Button(titles[id] ?? id) { pick(id) }
                        .buttonStyle(HButtonStyle(id == on ? .primary : .secondary))
                }
            }
        }
    }
}
