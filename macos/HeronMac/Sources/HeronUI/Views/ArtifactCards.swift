import SwiftUI
import HeronText
import HeronCore

extension Artifact.Kind {
    var title: String {
        switch self {
        case .document: "Document"
        case .tracker: "Tracker"
        case .page: "Page"
        case .other: "Artifact"
        }
    }
    var plural: String { title + "s" }
    var symbol: String {
        switch self {
        case .document: "doc.text"
        case .tracker: "tablecells"
        case .page: "macwindow"
        case .other: "square.on.square"
        }
    }
}

/// A small sheet of paper with the first lines of what a bot made. Plain text only: nothing is opened to draw it.
struct ArtifactCard: View {
    static var small: CGSize { CGSize(width: HeronText.room(190), height: HeronText.room(112)) }
    let artifact: Artifact
    var size = ArtifactCard.small
    let onOpen: () -> Void
    @State private var hovering = false
    @Environment(\.heronTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isSmall: Bool { size.height <= Self.small.height }

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: isSmall ? 3 : Spacing.s2) {
                HStack(spacing: Spacing.s1) {
                    Text(artifact.title).font(.system(size: HeronText.scaled(isSmall ? 13 : 16), weight: .semibold, design: .serif)).foregroundStyle(theme.ink).lineLimit(1)
                    Spacer(minLength: 0)
                    if artifact.outside { Image(systemName: "globe").font(.system(size: HeronText.scaled(isSmall ? 11 : 12))).foregroundStyle(theme.outside) }
                    Image(systemName: artifact.kind.symbol).font(.system(size: HeronText.scaled(isSmall ? 11 : 12))).foregroundStyle(theme.ink3)
                }
                Text(Fmt.relative(artifact.updated)).font(.system(size: HeronText.scaled(isSmall ? 11 : 12))).foregroundStyle(theme.ink3)
                lines
                Spacer(minLength: 0)
            }
            .padding(isSmall ? 10 : Spacing.s3)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(theme.surface))
            .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).stroke(hovering ? theme.accent : theme.cardBorder, lineWidth: theme.cardBorderWidth))
            .shadow(color: .black.opacity(hovering ? 0.12 : 0.05), radius: hovering ? 8 : 3, y: hovering ? 4 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Picked up from the desk: it lifts and tips a little.
        .rotationEffect(.degrees(hovering && !reduceMotion ? -1.2 : 0))
        .offset(y: hovering && !reduceMotion ? -2 : 0)
        .animation(Motion.animation(Motion.fast, reduceMotion: reduceMotion), value: hovering)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(artifact.kind.title): \(artifact.title)" + (artifact.outside ? ", uses outside content" : ""))
        .accessibilityAction { onOpen() }
    }

    private var font: Font { .system(size: HeronText.scaled(isSmall ? 11 : 13)) }

    /// A tracker's preview has a tab between its cells.
    @ViewBuilder private var lines: some View {
        let rows = artifact.preview.components(separatedBy: "\n").prefix(isSmall ? 3 : 6)
        if artifact.kind == .tracker {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                    HStack(spacing: Spacing.s1) {
                        ForEach(Array(row.components(separatedBy: "\t").enumerated()), id: \.offset) { _, cell in
                            Text(cell).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .font(i == 0 ? font.weight(.semibold) : font)
                    if i == 0 { Rectangle().fill(theme.hairline).frame(height: 1) }
                }
            }
            .foregroundStyle(theme.ink2)
        } else {
            Text(rows.joined(separator: "\n")).font(font).foregroundStyle(theme.ink2).multilineTextAlignment(.leading)
        }
    }
}

/// The cards for what one task or conversation made: the newest three, and the way to the rest.
struct ArtifactCardRow: View {
    let artifacts: [Artifact]
    let model: AppModel
    @Environment(\.heronTheme) private var theme

    var body: some View {
        HStack(alignment: .bottom, spacing: Spacing.s3) {
            ForEach(artifacts.suffix(3)) { a in
                ArtifactCard(artifact: a) { Task { await model.openArtifact(a.id) } }
            }
            if artifacts.count > 3 {
                Button("\(artifacts.count - 3) more") { model.go(.artifacts) }.buttonStyle(HButtonStyle(.link))
            }
        }
    }
}

/// Under a task: a thin line curves from the task to what was made for it.
struct TaskArtifacts: View {
    let taskID: Int
    let model: AppModel
    @Environment(\.heronTheme) private var theme

    var body: some View {
        let made = model.artifacts.made(for: taskID)
        if !made.isEmpty {
            HStack(alignment: .top, spacing: 0) {
                Branch().stroke(theme.ink3.opacity(0.6), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
                    .frame(width: Spacing.s5, height: ArtifactCard.small.height / 2).accessibilityHidden(true)
                ArtifactCardRow(artifacts: made, model: model)
            }
            .padding(.leading, Spacing.s4 + 8).padding(.trailing, Spacing.s4).padding(.bottom, Spacing.s3)
            // The rows around it are centred.
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private struct Branch: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: r.minX, y: r.minY))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY - 10))
            p.addQuadCurve(to: CGPoint(x: r.minX + 10, y: r.maxY), control: CGPoint(x: r.minX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            return p
        }
    }
}

/// The sidebar's pinned artifacts. One view, so it can sit anywhere in a list.
struct PinnedArtifacts: View {
    let model: AppModel
    @Environment(\.heronTheme) private var theme

    var body: some View {
        if !model.artifacts.pinned.isEmpty {
            Section {
                ForEach(model.artifacts.pinned) { a in
                    let isOpen = model.selection == .artifacts && model.artifacts.opened?.artifact.id == a.id
                    Button { Task { await model.openArtifact(a.id) } } label: {
                        HStack(spacing: Spacing.s2) {
                            Image(systemName: a.kind.symbol).foregroundStyle(theme.ink3).frame(width: 20)
                            Text(a.title).lineLimit(1).foregroundStyle(isOpen ? theme.ink : theme.ink2)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu { Button("Unpin") { Task { await model.artifacts.setPinned(a.id, false) } } }
                    .accessibilityLabel("\(a.kind.title): \(a.title)")
                }
            } header: { SectionLabel(Self.title) }
        }
    }

    static let title = "Pinned artifacts"
}
