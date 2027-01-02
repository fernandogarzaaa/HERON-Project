import SwiftUI
import HeronText

/// "Find your way around": where to type, how to talk, and what each everyday page is for. It opens once, after the
/// guide or an update, and from the Help menu whenever it is wanted.
struct WayAroundView: View {
    let agentName: String
    let onStart: () -> Void
    let onClose: () -> Void
    var onTour: (() -> Void)?
    @Environment(\.heronTheme) private var theme

    /// What a place is for, and the pages in it by name.
    static func about(_ place: Place) -> String {
        let inside = place.pages.filter { $0 != place.front }.map(\.title)
        return "\(place.front.purpose). Also here: \(inside.formatted(.list(type: .and)))."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            Text("Find your way around").font(HeronFont.large).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: Spacing.s3) {
                way("text.cursor", "Type", "Write in the box on Home or at the bottom of Chat, and press Return. ⌘N starts a new conversation.")
                way("magnifyingglass", "Search", "⌘K finds every page, chat, file and setting, and does things: try “remind me to call the bank on Friday”.")
                way("mic", "Talk", "Press Talk beside the box, or \(TalkHotKey.label) from any app. Press it again to stop.")
                way("phone", "Call", "Press Call in Chat, or ⇧⌘C, for a spoken conversation with \(agentName) on screen.")
                way("hand.raised", "Say yes or no", "Review requests from \(agentName) on Home, under Needs you. Your permissions determine which actions need a yes.")
            }
            SectionLabel("In the sidebar")
            HScroll(maxHeight: 300) {
                RowGroup {
                    ForEach(Place.allCases) { place in
                        if place != .home { RowDivider() }
                        HStack(alignment: .firstTextBaseline, spacing: Spacing.s3) {
                            Image(systemName: place.symbol).foregroundStyle(theme.accent).frame(width: HeronText.room(22))
                            Text(place.title).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink).frame(width: HeronText.room(92), alignment: .leading)
                            Text(Self.about(place)).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, Spacing.s4).padding(.vertical, 7)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            HStack {
                if let onTour {
                    Button(action: onTour) { Label("Feature tour", systemImage: "map") }
                        .buttonStyle(HButtonStyle(.secondary))
                } else {
                    Text("Open this again from Help.").font(HeronFont.callout).foregroundStyle(theme.ink3)
                }
                Spacer()
                Button("Close", action: onClose).buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
                Button("Start a conversation", action: onStart).buttonStyle(HButtonStyle(.primary)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(Spacing.s6)
        .frame(width: 640)
        .background(theme.window)
    }

    private func way(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: Spacing.s3) {
            Image(systemName: symbol).font(HeronFont.plain(.title2)).foregroundStyle(theme.accent).frame(width: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(HeronFont.title3).foregroundStyle(theme.ink)
                Text(text).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
