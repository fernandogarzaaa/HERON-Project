import SwiftUI
import HeronAvatar
import HeronCore

/// Changing the office: in the owner's own words first, then style, colours and furniture. It offers what `room.js` knows, with
/// the words of the browser's panel (assets/office/decorate.js), so change both together.
struct OfficeDecorator: View {
    let room: OfficeRoomStore
    /// Closes the panel. nil only stops the changing.
    var done: (() -> Void)? = nil
    @State private var words = ""
    @State private var page = Page.style
    @Environment(\.heronTheme) private var theme

    private enum Page: String, CaseIterable, Identifiable {
        case style = "Style", colours = "Colours", furniture = "Furniture"
        var id: String { rawValue }
    }

    /// A surface of the room and the colours it is offered in.
    private struct Surface: Identifiable {
        let name: String
        let part: WritableKeyPath<OfficePlan, String>
        let colours: [String]
        var id: String { name }
    }

    private static let surfaces: [Surface] = [
        Surface(name: "Walls", part: \.wallColor, colours: ["#f3eee5", "white", "cream", "stone", "sky", "slate", "mint", "forest", "blush", "brick", "lemon", "night"]),
        Surface(name: "Floor", part: \.floorColor, colours: ["oak", "walnut", "cream", "stone", "charcoal", "sky", "reed", "brick"]),
        Surface(name: "Wood", part: \.wood, colours: ["#e7cfac", "oak", "walnut", "white", "charcoal"]),
        Surface(name: "Fabric", part: \.cloth, colours: ["#6e9cc0", "slate", "sky", "lagoon", "forest", "rose", "brick", "cream", "charcoal"]),
        Surface(name: "Lamps and pots", part: \.accent, colours: ["clay", "brick", "rose", "lagoon", "forest", "slate", "white", "night"]),
    ]

    private var planner: OfficePlanner { .shared }
    private var choices: OfficeChoices { planner.choices }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.s4) {
                HStack {
                    Text("Your office").font(HeronFont.title2).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Done") { if let done { done() } else { room.finish() } }.buttonStyle(HButtonStyle(.secondary))
                }
                describing
                HStack(spacing: Spacing.s2) {
                    Button("Undo") { room.undo() }.buttonStyle(HButtonStyle(.secondary)).disabled(!room.canUndo)
                    Button("Redo") { room.redo() }.buttonStyle(HButtonStyle(.secondary)).disabled(!room.canRedo)
                    Button("Start again") { room.startAgain() }.buttonStyle(HButtonStyle(.link))
                }
                Picker("What to change", selection: $page) {
                    ForEach(Page.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                if let plan = room.plan {
                    switch page {
                    case .style: styles(plan)
                    case .colours: colours(plan)
                    case .furniture: furniture(plan)
                    }
                }
            }
            .padding(Spacing.s4)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous).fill(theme.surface))
        .overlay(RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous).stroke(theme.cardBorder, lineWidth: theme.cardBorderWidth))
        .shadow(color: .black.opacity(0.14), radius: 14, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Change the room")
    }

    // MARK: In words

    private var describing: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Say what you want")
            TextField("For example, blue walls and a red sofa", text: $words, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...4)
                .onSubmit(ask)
                .accessibilityLabel("Say what you want")
            HStack(spacing: Spacing.s2) {
                Button("Change it", action: ask)
                    .buttonStyle(HButtonStyle(.primary))
                    .disabled(room.isAsking || words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if room.isAsking {
                    ProgressView().controlSize(.small)
                    Text("Changing it…").font(HeronFont.callout).foregroundStyle(theme.ink2)
                }
            }
            if !room.note.isEmpty {
                Text(room.note).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            if let failure = room.failure {
                Text(failure).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func ask() {
        let asked = words
        Task { if await room.ask(asked), words == asked { words = "" } }
    }

    // MARK: Style

    @ViewBuilder private func styles(_ plan: OfficePlan) -> some View {
        section("Room style") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: Spacing.s2)], spacing: Spacing.s2) {
                ForEach(choices.styles) { style in
                    let on = plan.style == style.key
                    Button { room.style(style.key) } label: {
                        VStack(spacing: Spacing.s1) {
                            small(style)
                            Text(style.name).font(HeronFont.callout).foregroundStyle(theme.ink).lineLimit(1).minimumScaleFactor(0.85)
                        }
                        .padding(5)
                        .frame(maxWidth: .infinity)
                        .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).stroke(on ? theme.accent : theme.cardBorder, lineWidth: on ? 2 : 1))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(style.name)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            if room.isArranged {
                Button("Use its furniture too") { room.useItsFurniture() }.buttonStyle(HButtonStyle(.secondary))
            }
        }
        section("Outside the window") { chips(choices.views, plan.view) { room.set(\.view, $0) } }
        section("Room size") {
            HStack(spacing: Spacing.s1) {
                chip("Regular", on: !plan.big) { room.set(\.big, false) }
                chip("Big", on: plan.big) { room.set(\.big, true) }
            }
        }
    }

    /// The wall, the floor, a sofa and a pot, in the colours of a style.
    private func small(_ style: OfficeChoices.Style) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .bottom, spacing: 5) {
                block(style.cloth)
                block(style.accent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .background(Color(nsColor: OfficeColor(css: style.wall).platformColor))
            Color(nsColor: OfficeColor(css: style.floor).platformColor).frame(height: 19)
        }
        .frame(height: 48)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .accessibilityHidden(true)
    }

    private func block(_ css: String) -> some View {
        UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4).fill(Color(nsColor: OfficeColor(css: css).platformColor)).frame(width: 20, height: 13)
    }

    // MARK: Colours

    private func colours(_ plan: OfficePlan) -> some View {
        ForEach(Self.surfaces) { surface in
            section(surface.name) {
                if surface.part == \OfficePlan.wallColor { chips(choices.walls, plan.wall) { room.set(\.wall, $0) } }
                if surface.part == \OfficePlan.floorColor { chips(choices.floors, plan.floor) { room.set(\.floor, $0) } }
                OfficeColours(title: surface.name, colours: surface.colours, value: plan[keyPath: surface.part]) { room.set(surface.part, $0) }
            }
        }
    }

    // MARK: Furniture

    @ViewBuilder private func furniture(_ plan: OfficePlan) -> some View {
        section("In your office") {
            Picker("Choose a piece in the office", selection: Binding(get: { room.picked }, set: { room.pick($0) })) {
                Text("Choose a piece to change").tag(String?.none)
                ForEach(named) { Text($0.name).tag(Optional($0.id)) }
            }
            .labelsHidden()
            Text("Or click it in the room and drag it. Arrow keys move it, R turns it, Delete takes it out.")
                .font(HeronFont.callout).foregroundStyle(theme.ink3).fixedSize(horizontal: false, vertical: true)
        }
        ForEach(choices.groups, id: \.self) { group in
            section("Add: \(group.lowercased())") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: Spacing.s2)], spacing: Spacing.s2) {
                    ForEach(choices.kinds.filter { $0.group == group }) { kind in
                        Button { room.add(kind.key) } label: {
                            VStack(spacing: Spacing.s1) {
                                OfficeThingPicture(kind: kind.key, plan: plan)
                                Text(kind.name).font(HeronFont.callout).foregroundStyle(theme.ink).lineLimit(2).multilineTextAlignment(.center)
                            }
                            .padding(5)
                            .frame(maxWidth: .infinity)
                            .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).stroke(theme.cardBorder, lineWidth: 1))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Add: \(kind.name)")
                    }
                }
            }
        }
    }

    private struct Named: Identifiable {
        let id: String
        let name: String
    }

    /// Everything in the room, numbered where there is more than one of a kind.
    private var named: [Named] {
        let all = room.standing
        let many = Dictionary(grouping: all, by: \.kind).mapValues(\.count)
        var count: [String: Int] = [:]
        return all.map { piece in
            count[piece.kind, default: 0] += 1
            let name = choices.kind(piece.kind)?.name ?? piece.kind
            return Named(id: piece.id, name: many[piece.kind, default: 1] > 1 ? "\(name) \(count[piece.kind, default: 1])" : name)
        }
    }

    // MARK: Parts

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel(title)
            content()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private func chips(_ list: [OfficeChoices.Choice], _ now: String, _ pick: @escaping (String) -> Void) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: Spacing.s1)], alignment: .leading, spacing: Spacing.s1) {
            ForEach(list) { choice in chip(choice.name, on: choice.key == now) { pick(choice.key) } }
        }
    }

    private func chip(_ name: String, on: Bool, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Text(name).font(HeronFont.callout).lineLimit(1).minimumScaleFactor(0.85)
                .foregroundStyle(on ? theme.onAccent : theme.ink)
                .frame(maxWidth: .infinity).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(on ? theme.accent : theme.raised))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Round colour buttons, and one for any other colour.
struct OfficeColours: View {
    let title: String
    let colours: [String]
    let value: String
    let onPick: (String) -> Void
    @Environment(\.heronTheme) private var theme

    private static let names: [String: String] = [
        "slate": "Blue", "sky": "Light blue", "lagoon": "Teal", "reed": "Green", "rose": "Pink", "clay": "Terracotta", "cream": "Cream",
        "night": "Dark blue", "white": "White", "brick": "Brick red", "forest": "Dark green", "stone": "Grey", "oak": "Oak", "walnut": "Walnut",
        "charcoal": "Charcoal", "mint": "Mint", "blush": "Blush", "lemon": "Pale yellow", "#f3eee5": "Warm white", "#e7cfac": "Light wood", "#6e9cc0": "Soft blue",
    ]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 28), spacing: 5)], alignment: .leading, spacing: 5) {
            ForEach(colours, id: \.self, content: swatch)
            OwnColour(title: title, value: value, paint: { OfficePlanner.shared.paint($0) }, onPick: onPick)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private func swatch(_ colour: String) -> some View {
        let on = value == colour, name = Self.names[colour] ?? colour
        return Button { onPick(colour) } label: {
            Circle().fill(Color(nsColor: OfficePlanner.shared.paint(colour).platformColor)).frame(width: 22, height: 22)
                .overlay(Circle().stroke(theme.ink.opacity(0.2), lineWidth: 1))
                .padding(3)
                .overlay(Circle().stroke(on ? theme.accent : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A piece of furniture in the room's own colours. It is drawn once it is on screen, one after the other.
private struct OfficeThingPicture: View {
    let kind: String
    let plan: OfficePlan
    @State private var picture: CGImage?

    private static let side: CGFloat = 72

    var body: some View {
        ZStack {
            if let picture { Image(decorative: picture, scale: 2).resizable().scaledToFit() }
        }
        .frame(width: Self.side, height: Self.side)
        .task(id: [plan.wood, plan.cloth, plan.accent]) {
            await Task.yield()
            guard !Task.isCancelled else { return }
            picture = OfficeThing.image(kind, in: plan, pixels: Int(Self.side * 2))
        }
        .accessibilityHidden(true)
    }
}

/// What can be done with the chosen piece. Everything a drag does can be done here too.
struct OfficePieceBar: View {
    let room: OfficeRoomStore
    let piece: OfficeBuilt.Standing
    @Environment(\.heronTheme) private var theme

    private static let colours = ["slate", "sky", "lagoon", "reed", "rose", "brick", "clay", "cream", "white", "charcoal"]

    var body: some View {
        let kind = OfficePlanner.shared.choices.kind(piece.kind), name = kind?.name ?? piece.kind
        VStack(alignment: .leading, spacing: Spacing.s3) {
            HStack {
                Text(name).font(HeronFont.callout.weight(.semibold)).foregroundStyle(theme.ink)
                Spacer()
                Button("Done") { room.pick(nil) }.buttonStyle(HButtonStyle(.secondary))
            }
            HStack(spacing: Spacing.s1) {
                if piece.wall == nil { Button("Turn") { room.turn() } }
                if kind?.sized == true { Button("Size") { room.resize() } }
                if kind?.pictured == true { Button("Picture") { room.changePicture() } }
                arrow("arrow.left", "Move left", -1, 0)
                arrow("arrow.right", "Move right", 1, 0)
                arrow("arrow.up", piece.wall == nil ? "Move back" : "Move up", 0, -1)
                arrow("arrow.down", piece.wall == nil ? "Move forward" : "Move down", 0, 1)
                if kind?.stays == false { Button("Remove") { room.remove() } }
            }
            .buttonStyle(HButtonStyle(.secondary))
            if kind?.stays == true {
                Text("Agents need this one, so it can move but not leave.").font(HeronFont.callout).foregroundStyle(theme.ink2)
            } else if kind?.colored == true {
                OfficeColours(title: name, colours: Self.colours, value: piece.color ?? "") { room.paint($0) }
            }
        }
        .padding(Spacing.s3)
        .background(RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous).fill(theme.surface))
        .overlay(RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous).stroke(theme.cardBorder, lineWidth: theme.cardBorderWidth))
        .shadow(color: .black.opacity(0.14), radius: 14, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
    }

    private func arrow(_ symbol: String, _ name: String, _ right: Double, _ down: Double) -> some View {
        Button { room.nudge(right, down) } label: { Image(systemName: symbol) }.help(name).accessibilityLabel(name)
    }
}
