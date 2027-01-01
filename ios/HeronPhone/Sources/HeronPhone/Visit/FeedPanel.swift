#if os(iOS)
import SwiftUI

/// Compact treat picker. Choosing a treat feeds Heron and closes the panel.
struct FeedPanel: View {
    let care: VisitCare
    let name: String
    let localOnly: Bool
    var most: CGFloat = 420
    let feed: (VisitTreat) -> Void
    /// A chip is as wide as two short words, at any text size. The row scrolls sideways when four no longer fit.
    @ScaledMetric(relativeTo: .caption) private var chipWidth: CGFloat = 84
    @ScaledMetric(relativeTo: .caption) private var chipHeight: CGFloat = 78

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    PanelHead("Feed treat", careLine)
                    if localOnly { Text("The count stays on this phone.").font(.footnote) }
                    PanelRow(spacing: 8) {
                        ForEach(VisitTreat.allCases) { treat in
                            treatChip(treat)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(EdgeInsets(top: 20, leading: 16, bottom: 8, trailing: 16))
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(maxWidth: .infinity, maxHeight: most, alignment: .top)
    }

    private var careLine: String {
        if care.fedCount == 0 { return "Pick something warm. \(name) keeps count." }
        // The record calls it the favourite, but it holds what was given last.
        let last = VisitTreat(rawValue: care.favoriteTreat)?.title ?? "a treat"
        return "Fed \(care.fedCount)× · last time \(last)"
    }

    private func treatChip(_ treat: VisitTreat) -> some View {
        Button {
            feed(treat)
        } label: {
            VStack(spacing: 6) {
                Image(systemName: treat.symbol).font(.title3)
                // "Espresso Bean" and "Warm Croissant" need a second line at this width.
                Text(treat.title).font(.caption.weight(.semibold)).lineLimit(2).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 6)
            .frame(width: chipWidth).frame(minHeight: chipHeight)
            .background(Look.raised, in: .rect(cornerRadius: 16))
        }
        .accessibilityLabel(treat.title)
    }
}
#endif
