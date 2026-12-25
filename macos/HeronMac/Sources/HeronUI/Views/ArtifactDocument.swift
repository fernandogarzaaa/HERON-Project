import SwiftUI
import HeronCore

/// A document a bot wrote. Its pictures are not loaded, and its links only reach `onLink`.
struct ArtifactDocumentView: View {
    let markdown: String
    let title: String
    let onLink: (ArtifactLink) -> Void
    @Environment(\.heronTheme) private var theme
    @Environment(\.heronTextScale) private var scale

    private var blocks: [ArtifactBlock] {
        let all = ArtifactBlock.parse(markdown)
        // The reader shows the title already.
        if case .heading(1, let first)? = all.first, first.caseInsensitiveCompare(title) == .orderedSame { return Array(all.dropFirst()) }
        return all
    }

    /// Bold, italics, code and links. A link holds its address under Heron's own scheme; anything but a web address is only text.
    static func styled(_ text: String) -> AttributedString { ArtifactLink.words(text) }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: Spacing.s3) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in draw(block) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(theme.ink)
        .textSelection(.enabled)
        .environment(\.openURL, OpenURLAction { url in
            if let link = ArtifactLink.from(held: url) { onLink(link) }
            return .handled
        })
    }

    private var reading: Font { HeronFont.reading(scale: scale) }

    private func words(_ text: String, _ font: Font) -> some View {
        Text(Self.styled(text)).font(font).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func draw(_ block: ArtifactBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            words(text, level == 1 ? HeronFont.title : level == 2 ? HeronFont.title2 : HeronFont.title3)
                .padding(.top, level < 3 ? Spacing.s2 : 0).accessibilityAddTraits(.isHeader)
        case .paragraph(let text): words(text, reading)
        case .quote(let text):
            words(text, reading).foregroundStyle(theme.ink2).padding(.leading, Spacing.s3)
                .overlay(alignment: .leading) { Rectangle().fill(theme.hairline).frame(width: 2) }
        case .code(let text):
            Text(text).font(HeronFont.mono).frame(maxWidth: .infinity, alignment: .leading).padding(Spacing.s3)
                .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(theme.raised))
        case .rule: Rectangle().fill(theme.hairline).frame(height: 1)
        case let .item(mark, depth, text):
            HStack(alignment: .firstTextBaseline, spacing: Spacing.s2) {
                sign(mark)
                words(text, reading)
            }
            .padding(.leading, CGFloat(depth) * Spacing.s5)
        case let .table(header, rows):
            Grid(alignment: .topLeading, horizontalSpacing: Spacing.s4, verticalSpacing: Spacing.s2) {
                GridRow { ForEach(Array(header.enumerated()), id: \.offset) { _, cell in words(cell, reading.weight(.semibold)) } }
                Rectangle().fill(theme.hairline).frame(height: 1)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow { ForEach(Array(row.enumerated()), id: \.offset) { _, cell in words(cell, reading) } }
                }
            }
        }
    }

    @ViewBuilder private func sign(_ mark: ArtifactBlock.Mark) -> some View {
        switch mark {
        case .bullet: Text("•").foregroundStyle(theme.ink3)
        case .number(let n): Text(n).font(reading).monospacedDigit().foregroundStyle(theme.ink3)
        case .check(let done):
            Image(systemName: done ? "checkmark.square.fill" : "square").foregroundStyle(done ? theme.accent : theme.ink3)
                .accessibilityLabel(done ? "Done" : "Not done")
        }
    }
}
