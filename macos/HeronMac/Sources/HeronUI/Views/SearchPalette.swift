import SwiftUI
import HeronAvatar
import HeronCore
import HeronText

/// The search over the window: the box, what it found, and "Ask Heron" as the last line.
struct SearchPalette: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.heronSnapshotMode) private var snapshotMode
    @FocusState private var isTyping: Bool
    @State private var arrived = false

    private var search: SearchStore { model.search }

    var body: some View {
        let items = search.items
        ZStack(alignment: .top) {
            Color.black.opacity(theme.isDark ? 0.45 : 0.28).ignoresSafeArea()
                .contentShape(Rectangle()).onTapGesture { search.close() }
                .accessibilityLabel("Close the search").accessibilityAddTraits(.isButton)
            VStack(alignment: .leading, spacing: 0) {
                box
                RowDivider()
                list(items)
                RowDivider()
                Text(Reminder.read(search.query) == nil ? "Finds pages, chats, files, people, agents and every setting" : "Anything that sends, pays or deletes still asks you first")
                    .font(HeronFont.sub).foregroundStyle(theme.ink2).lineLimit(1)
                    .padding(.horizontal, Spacing.s4).padding(.vertical, Spacing.s3)
            }
            .frame(width: min(HeronText.room(580), 760))
            .background(RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous).fill(theme.surface).shadow(color: .black.opacity(0.28), radius: 24, y: 12))
            .overlay(RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous).stroke(theme.cardBorder, lineWidth: theme.cardBorderWidth))
            .clipShape(RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous))
            .padding(.top, 72).padding(.horizontal, Spacing.s6)
            .scaleEffect(arrived || reduceMotion || snapshotMode ? 1 : 0.97, anchor: .top)
            .accessibilityElement(children: .contain).accessibilityLabel("Search").accessibilityAddTraits(.isModal)
        }
        .onAppear {
            isTyping = true
            withAnimation(Motion.animation(Motion.spring, reduceMotion: reduceMotion)) { arrived = true }
        }
        .onExitCommand { search.close() }
    }

    private var box: some View {
        HStack(spacing: Spacing.s3) {
            Image(systemName: "magnifyingglass").font(HeronFont.title3).foregroundStyle(theme.ink2).accessibilityHidden(true)
            TextField("Search, or say what you want done", text: Bindable(search).query)
                .textFieldStyle(.plain).font(HeronFont.title2.weight(.regular)).foregroundStyle(theme.ink)
                .focused($isTyping)
                .onSubmit { search.chooseMarked() }
                .onKeyPress(.downArrow) { search.move(1); return .handled }
                .onKeyPress(.upArrow) { search.move(-1); return .handled }
                .accessibilityLabel("Search")
        }
        .padding(.horizontal, Spacing.s4).padding(.vertical, Spacing.s4)
    }

    private func list(_ items: [SearchItem]) -> some View {
        ScrollViewReader { scroll in
            HScroll(maxHeight: 400) {
                VStack(spacing: 1) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                        SearchRow(title: item.title, detail: item.detail, symbol: item.symbol, look: item.look, key: search.marked == i ? "↩" : nil, isMarked: search.marked == i) { search.choose(item) }
                            .id(i)
                    }
                    if !search.query.trimmingCharacters(in: .whitespaces).isEmpty {
                        if !items.isEmpty { RowDivider().padding(.vertical, Spacing.s1) }
                        SearchRow(title: "Ask \(model.agentName): “\(search.query.trimmingCharacters(in: .whitespaces))”", detail: "Starts a new chat with these words", symbol: "bubble.left",
                                  look: model.looks.shown.heron, key: "⌘↩", isMarked: search.marked == items.count) { search.ask() }
                            .keyboardShortcut(.return, modifiers: .command)
                            .id(items.count)
                    }
                }
                .padding(Spacing.s2).padding(.bottom, Spacing.s2)
            }
            // No bar at the side, so both edges match. A row that goes on below fades out instead of being cut.
            .scrollIndicators(.never)
            .mask { VStack(spacing: 0) { Color.black; LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: Spacing.s4) } }
            .onChange(of: search.marked) { _, now in scroll.scrollTo(now) }
        }
    }
}

private struct SearchRow: View {
    let title: String
    let detail: String
    let symbol: String
    let look: AgentLook?
    let key: String?
    let isMarked: Bool
    let action: () -> Void
    @Environment(\.heronTheme) private var theme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Spacing.s3) {
                Group {
                    if let look { AgentPortrait(look: look, size: 24) } else { Image(systemName: symbol).foregroundStyle(theme.accent) }
                }
                .frame(width: HeronText.room(26)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(HeronFont.body.weight(.medium)).foregroundStyle(theme.ink).lineLimit(1)
                    if !detail.isEmpty { Text(detail).font(HeronFont.callout).foregroundStyle(theme.ink2).lineLimit(1) }
                }
                Spacer(minLength: Spacing.s2)
                if let key {
                    Text(key).font(HeronFont.sub).foregroundStyle(theme.ink2)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: Radius.tag, style: .continuous).fill(theme.surface))
                        .overlay(RoundedRectangle(cornerRadius: Radius.tag, style: .continuous).stroke(theme.hairline, lineWidth: 1))
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, Spacing.s3).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(isMarked ? theme.accentSoft : theme.ink.opacity(hovering ? 0.05 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isMarked ? .isSelected : [])
    }
}
