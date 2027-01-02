import SwiftUI
import HeronText
import AppKit
import HeronCore

// MARK: Surfaces

public extension View {
    /// A card: `surface`, `card` radius, a hairline border (1 pt `ink` under Increase Contrast).
    func heronCard(padding: CGFloat = Spacing.s4) -> some View { modifier(HeronCard(padding: padding)) }
}

private struct HeronCard: ViewModifier {
    let padding: CGFloat
    @Environment(\.heronTheme) private var theme
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(theme.surface))
            .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).stroke(theme.cardBorder, lineWidth: theme.cardBorderWidth))
    }
}

/// The app's one scroll container. A page uses at most one, and never inside another.
///
/// - Without `maxHeight` it is a plain `ScrollView` that fills the space it is given: use it for a page body
///   that can outgrow the window (the transcript, a settings tab, a list screen).
/// - With `maxHeight` it is as tall as its content, up to that height, and becomes a `ScrollView` only when the
///   content is taller. Short content gets no scroll view and no empty space below it.
///
/// Under `heronFlatScroll` (`ImageRenderer` snapshots, which can't draw scroll views) it draws flat and clipped.
struct HScroll<Content: View>: View {
    var axes: Axis.Set = .vertical
    var maxHeight: CGFloat?
    @ViewBuilder var content: Content
    @Environment(\.heronFlatScroll) private var flat

    var body: some View {
        if flat, let maxHeight {
            // One layout pass, no state: the `Layout` asks the content for its natural height and reports
            // `min(natural, maxHeight)`; `clipped()` cuts it off only when it is taller.
            CappedHeightLayout(maxHeight: maxHeight) {
                content.frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .clipped()
        } else if flat {
            content.frame(maxWidth: .infinity, alignment: .topLeading).clipped()
        } else if let maxHeight {
            // A `ScrollView` reports its content's height when none is proposed, so the layout makes the box
            // as tall as the content up to `maxHeight`; the scroll view then only has something to scroll
            // when the content is taller.
            CappedHeightLayout(maxHeight: maxHeight, offersCappedHeight: true) {
                ScrollView(axes) { content.frame(maxWidth: .infinity, alignment: .topLeading) }
            }
        } else {
            ScrollView(axes) { content.frame(maxWidth: .infinity, alignment: .topLeading) }
        }
    }
}

/// Sizes its one child to its natural height for the proposed width, capped at `maxHeight`. With
/// `offersCappedHeight` the child is then given exactly that height (a `ScrollView` scrolls inside it);
/// without, it is laid out at its full natural height from the top, so a parent that clips shows its top part.
private struct CappedHeightLayout: Layout {
    var maxHeight: CGFloat
    var offersCappedHeight = false

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let natural = child.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? natural.width, height: min(natural.height, maxHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        child.place(at: bounds.origin, anchor: .topLeading,
                    proposal: ProposedViewSize(width: bounds.width, height: offersCappedHeight ? bounds.height : nil))
    }
}

/// One subject of a settings page: its name, and what belongs to it on a card.
struct SettingsCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel(title)
            VStack(alignment: .leading, spacing: Spacing.s2) { content }
                .frame(maxWidth: .infinity, alignment: .leading).heronCard()
        }
    }
}

// MARK: Buttons

public enum HButtonKind: Sendable { case primary, secondary, danger, link }

public struct HButtonStyle: ButtonStyle {
    let kind: HButtonKind
    public init(_ kind: HButtonKind = .secondary) { self.kind = kind }

    public func makeBody(configuration: Configuration) -> some View {
        StyledLabel(configuration: configuration, kind: kind)
    }

    private struct StyledLabel: View {
        let configuration: ButtonStyle.Configuration
        let kind: HButtonKind
        @Environment(\.heronTheme) private var theme
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var hovering = false

        var body: some View {
            let pressed = configuration.isPressed
            let hovered = hovering && enabled
            configuration.label
                .font(HeronFont.body.weight(kind == .link ? .regular : .medium))
                .foregroundStyle(foreground)
                .padding(.horizontal, kind == .link ? 0 : Spacing.s3)
                .padding(.vertical, kind == .link ? 0 : 5)
                .background {
                    if kind != .link {
                        RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(fill.opacity(pressed ? 0.85 : 1))
                    }
                }
                .overlay {
                    if kind == .secondary {
                        RoundedRectangle(cornerRadius: Radius.control, style: .continuous).stroke(hovered ? theme.ink3 : theme.hairline, lineWidth: 1)
                    }
                }
                .brightness(hovered && isFilled ? 0.05 : 0)
                .underline(hovered && kind == .link)
                .opacity(enabled || isFilled ? 1 : 0.45)
                .scaleEffect(pressed && kind != .link && !reduceMotion ? 0.97 : 1)
                .animation(Motion.fast, value: pressed)
                .animation(Motion.fast, value: hovering)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }

        private var isFilled: Bool { kind == .primary || kind == .danger }

        /// A main button that can't be pressed yet is plain grey with readable words: a faded one hides what it waits for.
        private var fill: Color {
            if isFilled, !enabled { return theme.ink.opacity(0.1) }
            return switch kind {
            case .primary: theme.accent
            case .danger: theme.danger
            case .secondary: theme.raised
            case .link: .clear
            }
        }

        private var foreground: Color {
            if isFilled, !enabled { return theme.ink2 }
            return switch kind {
            case .primary: theme.onAccent
            case .danger: theme.isDark ? Color.black : Color.white
            case .secondary: theme.ink
            case .link: theme.accent
            }
        }
    }
}

// MARK: Controls over a 3D scene

/// A rounded button for the bars that float over the office, the lake and a visit. The scene shows through its bar, so
/// the button is a pill and not a bordered box, as on the iPhone.
public struct ScenePillStyle: ButtonStyle {
    /// True while what the button opens is open.
    let isOn: Bool
    let strong: Bool
    public init(isOn: Bool = false, strong: Bool = false) {
        self.isOn = isOn
        self.strong = strong
    }

    public func makeBody(configuration: Configuration) -> some View {
        Pill(configuration: configuration, isOn: isOn, strong: strong)
    }

    private struct Pill: View {
        let configuration: ButtonStyle.Configuration
        let isOn: Bool, strong: Bool
        @Environment(\.heronTheme) private var theme
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var hovering = false

        var body: some View {
            let filled = isOn || strong
            configuration.label
                .labelStyle(.titleAndIcon)
                .font(HeronFont.body.weight(.medium))
                .foregroundStyle(filled ? theme.onAccent : theme.ink)
                .padding(.horizontal, Spacing.s3).padding(.vertical, 6)
                .background(Capsule().fill(filled ? theme.accent : theme.ink.opacity(hovering && enabled ? 0.12 : 0.06)))
                .brightness(filled && hovering && enabled ? 0.05 : 0)
                .opacity(enabled ? 1 : 0.45)
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
                .animation(Motion.fast, value: configuration.isPressed)
                .animation(Motion.fast, value: hovering)
                .contentShape(Capsule())
                .onHover { hovering = $0 }
        }
    }
}

extension View {
    /// The frosted, rounded bar that holds controls over a 3D scene.
    public func sceneBar() -> some View { modifier(SceneBar()) }
}

private struct SceneBar: ViewModifier {
    @Environment(\.heronTheme) private var theme
    @Environment(\.accessibilityReduceTransparency) private var solid

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous)
        content
            .padding(Spacing.s3)
            .background {
                if solid { shape.fill(theme.raised) } else { shape.fill(.regularMaterial) }
            }
            .overlay(shape.stroke(theme.hairline, lineWidth: 1))
            .shadow(color: .black.opacity(theme.isDark ? 0.35 : 0.12), radius: 12, y: 4)
    }
}

// MARK: Tags, labels

public enum HTagTone: Sendable { case neutral, ok, danger, waiting, outside, accent }

/// A small status tag: coloured fill, readable text, optional SF Symbol. Colour is never the only signal.
public struct HTag: View {
    let text: String
    let tone: HTagTone
    let symbol: String?
    @Environment(\.heronTheme) private var theme

    public init(_ text: String, tone: HTagTone = .neutral, symbol: String? = nil) {
        self.text = text
        self.tone = tone
        self.symbol = symbol
    }

    public var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).imageScale(.small) }
            Text(text)
        }
        .font(HeronFont.subLabel)
        .foregroundStyle(colors.fg)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: Radius.tag, style: .continuous).fill(colors.bg))
        .accessibilityElement(children: .combine)
    }

    private var colors: (fg: Color, bg: Color) {
        switch tone {
        case .neutral: (theme.ink2, theme.raised)
        case .ok: (theme.ok, theme.okSoft)
        case .danger: (theme.danger, theme.dangerSoft)
        case .waiting: (theme.waiting, theme.waitingSoft)
        case .outside: (theme.outside, theme.outsideSoft)
        case .accent: (theme.accent, theme.accentSoft)
        }
    }
}

struct SectionLabel: View {
    let text: String
    @Environment(\.heronTheme) private var theme
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(HeronFont.subLabel).foregroundStyle(theme.ink3).accessibilityAddTraits(.isHeader)
    }
}

// MARK: Checkbox and radio (drawn, so they look the same everywhere, including snapshots)

struct HCheckbox: View {
    @Binding var isOn: Bool
    let label: String
    @Environment(\.heronTheme) private var theme

    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(spacing: Spacing.s2) {
                ZStack {
                    RoundedRectangle(cornerRadius: Radius.tag, style: .continuous)
                        .fill(isOn ? theme.accent : theme.surface)
                    RoundedRectangle(cornerRadius: Radius.tag, style: .continuous)
                        .stroke(isOn ? theme.accent : theme.ink3, lineWidth: 1.2)
                    if isOn { Image(systemName: "checkmark").font(HeronText.symbol(10, weight: .bold)).foregroundStyle(theme.onAccent) }
                }
                .frame(width: HeronText.room(16), height: HeronText.room(16))
                Text(label).foregroundStyle(theme.ink)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

struct HRadioMark: View {
    let selected: Bool
    @Environment(\.heronTheme) private var theme
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        ZStack {
            Circle().stroke(selected ? theme.accent : theme.ink3, lineWidth: 1.2)
            if selected { Circle().fill(theme.accent).padding(3.5) }
        }
        .frame(width: 16, height: 16)
        .opacity(enabled ? 1 : 0.45)
    }
}

/// A radio row: a drawn mark, a title and an optional second line.
struct HRadioRow<Value: Hashable>: View {
    let value: Value
    @Binding var selection: Value
    let title: String
    var subtitle: String?
    @Environment(\.heronTheme) private var theme

    var body: some View {
        Button { selection = value } label: {
            HStack(alignment: .top, spacing: Spacing.s2) {
                HRadioMark(selected: selection == value).padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(theme.ink)
                    if let subtitle { Text(subtitle).font(HeronFont.callout).foregroundStyle(theme.ink2) }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selection == value ? .isSelected : [])
    }
}

// MARK: Empty, loading, banners

/// "What should we get done?"-style empty state: a serif title, one line of text, one action.
struct EmptyStateView: View {
    let title: String
    let text: String
    var actionTitle: String?
    var action: (() -> Void)?
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(spacing: Spacing.s3) {
            Text(title).font(HeronFont.emptyTitle).foregroundStyle(theme.ink).multilineTextAlignment(.center)
            Text(text).foregroundStyle(theme.ink2).multilineTextAlignment(.center).frame(maxWidth: 420)
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(HButtonStyle(.primary)).padding(.top, Spacing.s1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(Spacing.s8)
        .accessibilityElement(children: .contain)
    }
}

/// Skeleton rows for a list that is loading. They appear only after 300 ms, as flat `raised` blocks;
/// the shimmer stops under Reduce Motion.
struct SkeletonRows: View {
    var count = 4
    @Environment(\.heronTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false
    @State private var dim = false

    var body: some View {
        VStack(spacing: Spacing.s3) {
            ForEach(0..<count, id: \.self) { _ in
                RoundedRectangle(cornerRadius: Radius.tag, style: .continuous).fill(theme.raised).frame(height: 18)
            }
        }
        .opacity(visible ? (dim && !reduceMotion ? 0.55 : 1) : 0)
        .padding(Spacing.s6)
        .task {
            try? await Task.sleep(for: .milliseconds(300))
            visible = true
            if !reduceMotion { withAnimation(.easeInOut(duration: 0.9).repeatForever()) { dim = true } }
        }
        .accessibilityLabel("Loading")
    }
}

enum BannerKind { case info, warning, error }

struct BannerView: View {
    let kind: BannerKind
    let text: String
    var actionTitle: String?
    var action: (() -> Void)?
    var secondaryTitle: String?
    var secondaryAction: (() -> Void)?
    var onDismiss: (() -> Void)?
    @Environment(\.heronTheme) private var theme

    var body: some View {
        HStack(spacing: Spacing.s3) {
            Image(systemName: symbol).foregroundStyle(fg)
            Text(text).foregroundStyle(fg == theme.ink ? theme.ink : theme.ink)
            Spacer(minLength: 0)
            if let actionTitle, let action { Button(actionTitle, action: action).buttonStyle(HButtonStyle(.link)) }
            if let secondaryTitle, let secondaryAction { Button(secondaryTitle, action: secondaryAction).buttonStyle(HButtonStyle(.link)) }
            if let onDismiss {
                Button(action: onDismiss) { Image(systemName: "xmark") }
                    .buttonStyle(.plain).accessibilityLabel("Dismiss").foregroundStyle(theme.ink2)
            }
        }
        .padding(.horizontal, Spacing.s4)
        .padding(.vertical, Spacing.s2 + 2)
        .background(bg)
        .accessibilityElement(children: .combine)
    }

    private var bg: Color { kind == .error ? theme.dangerSoft : kind == .warning ? theme.waitingSoft : theme.accentSoft }
    private var fg: Color { kind == .error ? theme.danger : kind == .warning ? theme.waiting : theme.accent }
    private var symbol: String { kind == .error ? "exclamationmark.triangle" : kind == .warning ? "pause.circle" : "info.circle" }
}

// MARK: Markdown

/// Renders Markdown as served: paragraphs, headings and bullet lists, with inline bold, italics, links and
/// code. Text is never rewritten.
struct MarkdownText: View {
    let markdown: String
    var font: Font = HeronFont.body
    @Environment(\.heronTheme) private var theme

    private enum Block: Hashable { case heading(Int, String), bullet(String), paragraph(String) }

    private var blocks: [Block] {
        var out: [Block] = []
        var paragraph: [String] = []
        func flush() { if !paragraph.isEmpty { out.append(.paragraph(paragraph.joined(separator: " "))); paragraph = [] } }
        for raw in markdown.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flush(); continue }
            let hashes = line.prefix(while: { $0 == "#" }).count
            if (1...3).contains(hashes), line.dropFirst(hashes).first == " " {
                flush(); out.append(.heading(hashes, line.dropFirst(hashes).trimmingCharacters(in: .whitespaces)))
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                flush(); out.append(.bullet(String(line.dropFirst(2))))
            } else { paragraph.append(line) }
        }
        flush()
        return out
    }

    private func attributed(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let level, let t):
                    Text(attributed(t)).font(level == 1 ? HeronFont.title3 : HeronFont.headline).foregroundStyle(theme.ink)
                case .bullet(let t):
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.s2) {
                        Text("•").foregroundStyle(theme.ink3)
                        Text(attributed(t)).font(font).foregroundStyle(theme.ink)
                    }
                case .paragraph(let t):
                    Text(attributed(t)).font(font).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }
}

// MARK: Dates

enum Fmt {
    static func time(_ d: Date) -> String { format("HH:mm", d) }
    /// "09:30" for a real date, otherwise the core's own words ("tomorrow 10:00").
    static func time(of event: CalendarEvent) -> String { event.start.map { time($0) } ?? event.whenText }
    static func relative(_ d: Date, now: Date = Date()) -> String {
        let secs = now.timeIntervalSince(d)
        if abs(secs) < 60 { return "just now" }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.localizedString(for: d, relativeTo: now)
    }
    static func format(_ pattern: String, _ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = pattern
        return f.string(from: d)
    }
    static func tokens(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        return n >= 1000 ? String(format: "%.1fk", Double(n) / 1000) : String(n)
    }
}
