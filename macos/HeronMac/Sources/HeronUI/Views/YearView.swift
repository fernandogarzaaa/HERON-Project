import SwiftUI
import AppKit
import UniformTypeIdentifiers
import HeronAvatar
import HeronCore

/// What the owner puts on the year's picture. Agents' names are off at first, because a name can say something private.
struct YearChoices: Equatable {
    var worked = true
    var months = true
    var agents = true
    var names = false
    var saved = true
}

/// The year in numbers, and the picture of it to share. The picture is made on this Mac and goes nowhere by itself.
struct YearView: View {
    let model: AppModel
    @Environment(\.heronTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var choices = YearChoices()
    @State private var faces: [String: CGImage] = [:]
    @State private var picture: YearPicture?
    @State private var estimates: [String: String] = [:]
    @State private var saveError: String?
    @State private var lake: CGImage?
    /// The night lake is drawn, or can't be. The picture to share waits for this.
    @State private var lakeReady = false

    private struct Wish: Equatable { let year: RecapYear?, choices: YearChoices, faces: Set<String>, lakeReady: Bool }

    private var store: RecapStore { model.recap }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Your year with Heron").font(HeronFont.title).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
                Spacer()
                Picker("Year", selection: Binding(get: { store.year?.year ?? store.latestYear }, set: { year in Task { await store.loadYear(year) } })) {
                    ForEach([store.thisYear - 1, store.thisYear], id: \.self) { Text(verbatim: String($0)).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            .padding(Spacing.s5)
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            footer
        }
        .frame(width: 820, height: 620)
        .background(theme.surface)
        .task { await store.loadYear() }
        .task {
            // The painted lake gets onto the screen first.
            await Task.yield()
            lake = RecapLake.behindYear
            lakeReady = true
        }
        .task(id: store.year?.agents.map(\.id)) { await loadFaces() }
        .onChange(of: Wish(year: store.year, choices: choices, faces: Set(faces.keys), lakeReady: lakeReady), initial: true) { draw() }
    }

    @ViewBuilder private var content: some View {
        if let failure = store.yearState.failureText {
            EmptyStateView(title: "Couldn't load this", text: failure)
        } else if let year = store.year {
            if year.jobs == 0 {
                EmptyStateView(title: "No finished jobs counted in \(String(year.year))",
                               text: "Heron counts a job when an agent finishes work for you. An answer alone doesn't count.")
            } else {
                HStack(alignment: .top, spacing: Spacing.s6) {
                    YearPoster(year: year, choices: choices, faces: faces, shown: lake, waits: true)
                        .scaleEffect(0.66, anchor: .topLeading)
                        .frame(width: YearPoster.size.width * 0.66, height: YearPoster.size.height * 0.66, alignment: .topLeading)
                        .clipShape(RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous))
                    HScroll { options(year).frame(maxWidth: .infinity, alignment: .leading) }
                }
                .padding(.horizontal, Spacing.s5)
            }
        } else {
            SkeletonRows()
        }
    }

    private func options(_ year: RecapYear) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s5) {
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel("On the picture")
                Toggle("Hours worked", isOn: $choices.worked).disabled(year.workedSeconds < 60)
                Toggle("Jobs by month", isOn: $choices.months)
                Toggle("Your agents", isOn: $choices.agents)
                Toggle("Their names", isOn: $choices.names).disabled(!choices.agents)
                Toggle("Hours saved, by your own estimate", isOn: $choices.saved).disabled(year.savedMinutes == nil)
                Text("What the jobs were about, files and people are never on it.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel("Hours saved")
                Text("Heron can't know how long a job would have taken you. If you'd like this number, say how many minutes each agent's usual job took you before.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                ForEach(year.agents.filter { $0.name != nil }) { agent in estimateRow(agent) }
                if let error = store.estimateError {
                    Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func estimateRow(_ agent: RecapYear.Agent) -> some View {
        let name = agent.name ?? ""
        return HStack(spacing: Spacing.s2) {
            Text(name).foregroundStyle(theme.ink).lineLimit(1)
            Text(RecapWords.jobs(agent.jobs)).font(HeronFont.sub).foregroundStyle(theme.ink3)
            Spacer(minLength: Spacing.s2)
            TextField("0", text: Binding(get: { estimates[agent.id] ?? agent.estimateMinutes.map(String.init) ?? "" }, set: { estimates[agent.id] = $0 }))
                .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 56)
                .onSubmit { keepEstimate(agent) }
                .accessibilityLabel("Minutes \(name)'s usual job took you")
            Text("min").font(HeronFont.sub).foregroundStyle(theme.ink2)
            Button("Set") { keepEstimate(agent) }.buttonStyle(HButtonStyle(.link)).disabled(estimates[agent.id] == nil)
        }
    }

    private func keepEstimate(_ agent: RecapYear.Agent) {
        guard let typed = estimates[agent.id]?.trimmingCharacters(in: .whitespaces) else { return }
        // Anything that is no number is left in the field to be corrected.
        guard let minutes = typed.isEmpty ? 0 : Int(typed) else { return }
        Task {
            await store.estimate(minutes, for: agent.id)
            if store.estimateError == nil { estimates[agent.id] = nil }
        }
    }

    private var footer: some View {
        HStack(spacing: Spacing.s3) {
            if let saveError {
                Text(saveError).font(HeronFont.callout).foregroundStyle(theme.danger)
            } else {
                Text("The picture stays on this Mac until you share it.").font(HeronFont.callout).foregroundStyle(theme.ink3)
            }
            Spacer()
            if let picture {
                Button("Save…") { save(picture) }.buttonStyle(HButtonStyle(.secondary))
                ShareLink(item: picture, preview: SharePreview("My year with Heron Companion", image: picture.preview)) { Text("Share…") }
                    .buttonStyle(HButtonStyle(.secondary))
            }
            Button("Done") { dismiss() }.buttonStyle(HButtonStyle(.primary)).keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, Spacing.s5).padding(.vertical, Spacing.s4)
        .overlay(alignment: .top) { Rectangle().fill(theme.hairline).frame(height: 1) }
    }

    private func loadFaces() async {
        guard let year = store.year else { return }
        // Lit by the night lake they stand in on the picture, where that can be drawn.
        let onLake = RecapLake.behindYear != nil
        for id in YearPoster.cast(year) {
            guard let look = id == NamedAgent.defaultID ? model.looks.shown.heron : model.looks.shown.look(id: id) else { continue }
            let face: CGImage?
            if onLake {
                face = await PlacePicture.figure(look: look, mood: .done, in: RecapLake.night, pixels: 512)
            } else {
                face = await AvatarPicture.load(look: look, mood: .done, framing: .full, pixels: 512)
            }
            if let face { faces[id] = face }
        }
    }

    private func draw() {
        guard lakeReady, let year = store.year, year.jobs > 0 else { picture = nil; return }
        picture = YearPicture(YearPoster(year: year, choices: choices, faces: faces))
    }

    private func save(_ picture: YearPicture) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "My year with Heron Companion.png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try picture.png.write(to: url)
            saveError = nil
        } catch {
            saveError = describe(error)
        }
    }
}

/// The finished picture, as a file any app can take.
struct YearPicture: Transferable {
    let png: Data

    @MainActor init?(_ poster: YearPoster) {
        let renderer = ImageRenderer(content: poster)
        renderer.scale = 2
        guard let drawn = renderer.cgImage, let png = NSBitmapImageRep(cgImage: drawn).representation(using: .png, properties: [:]) else { return nil }
        self.png = png
    }

    var preview: Image { Image(nsImage: NSImage(data: png) ?? NSImage()) }

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { $0.png }.suggestedFileName("My year with Heron Companion.png")
    }
}

/// The picture itself, 1080 by 1350 pixels when shared. It is made only from `RecapYear`, which holds no titles, files or
/// people. Its sizes are fixed, because it is a picture and not a screen.
struct YearPoster: View {
    static let size = CGSize(width: 540, height: 675)

    let year: RecapYear
    let choices: YearChoices
    /// Drawn characters by agent.
    let faces: [String: CGImage]
    /// The night lake, when the screen has it already.
    var shown: CGImage? = nil
    /// On screen the body never draws the lake: the flat one shows until it is there. The shared picture has one look
    /// only, so it draws at once.
    var waits = false

    /// More night sky for a tall picture, kept clear of the words.
    private static let stars: [(x: Double, y: Double, r: Double)] = [
        (322, 74, 0.8), (356, 34, 1.3), (392, 92, 0.8), (428, 52, 0.9), (462, 24, 0.7), (498, 78, 1.4), (520, 40, 0.8),
        (268, 128, 0.7), (306, 150, 1.2), (348, 126, 0.7), (384, 168, 0.9), (446, 142, 0.8), (480, 176, 0.7), (516, 134, 1.0),
        (248, 200, 0.8), (290, 222, 0.7), (336, 206, 1.3), (402, 226, 0.7), (452, 210, 1.1), (506, 228, 0.8),
    ]

    /// Heron, and the four agents that finished the most jobs.
    static func cast(_ year: RecapYear) -> [String] {
        [NamedAgent.defaultID] + year.agents.map(\.id).filter { $0 != NamedAgent.defaultID }.prefix(4)
    }

    var body: some View {
        ZStack(alignment: .top) {
            backdrop
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: "My \(year.year) with Heron Companion").font(.system(size: 22, weight: .semibold, design: .serif))
                Text(year.jobs.formatted()).font(.system(size: 112, weight: .semibold, design: .serif)).minimumScaleFactor(0.5).lineLimit(1)
                Text(year.jobs == 1 ? "job finished" : "jobs finished").font(.system(size: 22, weight: .medium))
                if let since = RecapWords.countingSince(year) {
                    Text(since).font(.system(size: 13)).opacity(0.75).padding(.top, 2)
                }
                facts.padding(.top, 18)
                if choices.months { bars.padding(.top, 18) }
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(32)
            if choices.agents { characters.frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 26) }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .clipped()
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Picture: \(year.jobs) jobs finished in \(String(year.year))")
    }

    /// A still of the 3D lake by night, or the flat one where that can't be drawn. It is part of the view, so the
    /// shared picture has it too.
    @ViewBuilder private var backdrop: some View {
        if let lake = shown ?? (waits ? RecapLake.keptYear : RecapLake.behindYear) {
            Image(decorative: lake, scale: 2).resizable().interpolation(.high)
                .frame(width: Self.size.width, height: Self.size.height)
                // The words are white: the sky behind them stays dark, moon or not.
                .overlay { LinearGradient(colors: [.black.opacity(0.38), .black.opacity(0)], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.75)) }
        } else {
            Canvas { ctx, size in
                TodayLakePainter(palette: LakeSky.night.palette, hour: 23, now: Date(timeIntervalSinceReferenceDate: 0), still: true, rings: [],
                            lookedAt: nil, caughtAt: nil, legRing: .white, showsHeron: false, showsReeds: false).draw(ctx, size)
                for star in Self.stars {
                    ctx.fill(Path(ellipseIn: CGRect(x: star.x - star.r, y: star.y - star.r, width: star.r * 2, height: star.r * 2)),
                             with: .color(.white.opacity(star.r > 1 ? 0.9 : 0.6)))
                }
            }
        }
    }

    @ViewBuilder private var facts: some View {
        VStack(alignment: .leading, spacing: 5) {
            if choices.worked, year.workedSeconds >= 60 { Text("My agents worked \(RecapWords.hours(minutes: year.workedSeconds / 60))") }
            if choices.saved, let saved = year.savedMinutes { Text("About \(RecapWords.hours(minutes: saved)) saved, by my own estimate") }
            if choices.months, let month = RecapWords.busiest(year) { Text("Busiest in \(month)") }
        }
        .font(.system(size: 17, weight: .medium))
    }

    private var bars: some View {
        let most = max(1, year.months.max() ?? 1)
        return HStack(alignment: .bottom, spacing: 8) {
            ForEach(Array(year.months.enumerated()), id: \.offset) { i, jobs in
                VStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 3).fill(.white.opacity(jobs > 0 ? 0.9 : 0.2))
                        .frame(height: jobs > 0 ? max(4, 60 * CGFloat(jobs) / CGFloat(most)) : 2)
                    Text(RecapWords.months[i].prefix(1)).font(.system(size: 11)).opacity(0.75)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
        }
        .frame(height: 80)
    }

    private var characters: some View {
        HStack(alignment: .bottom, spacing: -14) {
            ForEach(Self.cast(year), id: \.self) { id in
                if let face = faces[id] {
                    VStack(spacing: 2) {
                        Image(decorative: face, scale: 2).resizable().interpolation(.high).scaledToFit()
                            .frame(width: id == NamedAgent.defaultID ? 170 : 104)
                        if choices.names, let name = year.agents.first(where: { $0.id == id })?.name {
                            Text(name).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white).lineLimit(1).frame(maxWidth: 96)
                        }
                    }
                }
            }
        }
    }
}
