import SwiftUI
import AppKit
import HeronAvatar
import HeronCore
import HeronText

/// The sidebar: who Heron is and what it is doing, the search, five places, and Pause and Settings at the foot.
struct SidebarView: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        VStack(spacing: 0) {
            header
            searchField
            HScroll {
                VStack(spacing: 2) {
                    ForEach(Place.rows) { place in
                        SidebarRow(title: place.title, symbol: place.symbol, isOn: model.selection.place == place,
                                   count: place == .home ? model.waitingCount : 0) { model.go(place.front) }
                    }
                }
                .padding(.horizontal, Spacing.s2).padding(.vertical, Spacing.s1)
            }
            .focusable().focusEffectDisabled()
            .onMoveCommand(perform: move)
            .accessibilityElement(children: .contain).accessibilityLabel("Places")
            foot
        }
        .background(reduceTransparency ? AnyShapeStyle(theme.sidebar) : AnyShapeStyle(theme.sidebar.opacity(0.88)))
    }

    /// The arrow keys walk the places, as in any sidebar.
    private func move(_ direction: MoveCommandDirection) {
        let here = Place.rows.firstIndex(of: model.selection.place) ?? Place.rows.count
        let next = direction == .up ? here - 1 : direction == .down ? here + 1 : here
        if next != here, Place.rows.indices.contains(next) { model.go(Place.rows[next].front) }
    }

    private var header: some View {
        Button { model.openSettings(.heron) } label: {
            HStack(spacing: Spacing.s3) {
                AvatarView(style: model.preferences.avatarStyle, state: model.avatar.state, name: model.agentName, size: 40,
                           image: model.preferences.avatarStyle == .image ? DisplayPreferences.avatarImage() : nil)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.agentName).font(HeronFont.title3).foregroundStyle(theme.ink).lineLimit(1)
                    Text(model.sidebarStatus).font(HeronFont.sub).foregroundStyle(model.waitingCount > 0 ? theme.waiting : theme.ink2).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Spacing.s4).padding(.vertical, Spacing.s3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(model.agentName). \(model.sidebarStatus)")
        .accessibilityHint("Opens its name and character")
        .help("Name and character")
    }

    private var searchField: some View {
        Button { model.search.open() } label: {
            HStack(spacing: Spacing.s2) {
                Image(systemName: "magnifyingglass").accessibilityHidden(true)
                Text("Search")
                Spacer(minLength: 0)
                Text("⌘K").foregroundStyle(theme.ink3).accessibilityHidden(true)
            }
            .font(HeronFont.body).foregroundStyle(theme.ink2)
            .padding(.horizontal, Spacing.s2).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(theme.surface.opacity(0.8)))
            .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).stroke(theme.cardBorder, lineWidth: theme.cardBorderWidth))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!model.canSearch)
        .help("Find anything, or say what you want done (⌘K)")
        .padding(.horizontal, Spacing.s3).padding(.bottom, Spacing.s3)
    }

    private var foot: some View {
        VStack(spacing: 2) {
            SidebarRow(title: model.paused ? "Resume \(model.agentName)" : "Pause \(model.agentName)", symbol: model.paused ? "play.circle" : "pause.circle", isOn: false) {
                Task { await model.setPaused(!model.paused) }
            }
            .help(model.paused ? "Let \(model.agentName) start work by itself again" : "\(model.agentName) starts nothing by itself until you resume it")
            SidebarRow(title: "Settings", symbol: "gearshape", isOn: model.selection.place == .settings) { model.openSettingsList() }
                .help("Settings (⌘,)")
        }
        .padding(.horizontal, Spacing.s2).padding(.vertical, Spacing.s3)
    }
}

/// One row of the sidebar.
private struct SidebarRow: View {
    let title: String
    let symbol: String
    let isOn: Bool
    var count = 0
    let action: () -> Void
    @Environment(\.heronTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Spacing.s2) {
                Image(systemName: symbol).symbolVariant(isOn ? .fill : .none).foregroundStyle(theme.accent).frame(width: HeronText.room(22)).accessibilityHidden(true)
                Text(title).fontWeight(isOn ? .medium : .regular).foregroundStyle(theme.ink).lineLimit(1)
                Spacer(minLength: 0)
                if count > 0 {
                    Text("\(count)").font(HeronFont.subLabel).monospacedDigit().foregroundStyle(theme.waiting)
                        .contentTransition(.numericText())
                        .padding(.horizontal, 7).padding(.vertical, 1)
                        .background(Capsule().fill(theme.waitingSoft))
                        .transition(reduceMotion ? .opacity : .scale.combined(with: .opacity))
                }
            }
            .font(HeronFont.body)
            .padding(.horizontal, Spacing.s2).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                .fill(isOn ? theme.accentSoft : theme.ink.opacity(hovering ? 0.05 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.fast, value: hovering)
        .animation(Motion.animation(Motion.spring, reduceMotion: reduceMotion), value: count)
        .accessibilityLabel(count > 0 ? "\(title), \(count) waiting for you" : title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

extension AppModel {
    /// Under the name: what needs the owner, else what runs, else that nothing does.
    var sidebarStatus: String {
        if waitingCount > 0 { return waitingCount == 1 ? "1 thing needs you" : "\(waitingCount) things need you" }
        if paused { return "Paused" }
        switch avatar.state {
        case .thinking, .speaking: return statusLine
        default: break
        }
        let running = runs.running.count
        return running == 0 ? "Nothing running" : running == 1 ? "1 thing running" : "\(running) things running"
    }

    /// Nothing that waits for an answer, and no call or rehearsal, lies over the window.
    var canSearch: Bool { hasBootstrapped && !showsSetup && !practice.isActive && chat.liveApproval == nil && !showsRiskNoticeSheet }
}
