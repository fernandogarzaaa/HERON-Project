#if os(iOS)
import SwiftUI

/// Take Heron to a Mobile Office room or an outdoor floor. The lake stays one tap away.
struct TravelPanel: View {
    let visit: VisitPlace
    let show: (VisitPlace) -> Void
    let keep: (VisitPlace) -> Void
    var most: CGFloat = 420
    @State private var chosen: VisitPlace

    init(visit: VisitPlace, show: @escaping (VisitPlace) -> Void, keep: @escaping (VisitPlace) -> Void, most: CGFloat = 420) {
        (self.visit, self.show, self.keep, self.most) = (visit, show, keep, most)
        _chosen = State(initialValue: visit)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    PanelHead("Take it somewhere", chosen.title)
                    title("Lake")
                    PanelRow {
                        tile("Lake", on: chosen.kind == .lake, width: 84) { go(.lake) } picture: {
                            Image(systemName: "water.waves").font(.body).foregroundStyle(Look.accent)
                        }
                    }
                    title("Mobile Office")
                    PanelRow {
                        ForEach(VisitCatalog.offices) { room in
                            tile(room.name, on: chosen.kind == .office && chosen.id == room.id, width: 92) {
                                go(VisitPlace(kind: .office, id: room.id))
                            } picture: {
                                Image(systemName: "building.2").font(.callout).foregroundStyle(Look.ink)
                            }
                        }
                    }
                    title("Outdoor floors")
                    PanelRow {
                        ForEach(VisitCatalog.outdoors) { floor in
                            tile(floor.name, on: chosen.kind == .outdoor && chosen.id == floor.id, width: 92) {
                                go(VisitPlace(kind: .outdoor, id: floor.id))
                            } picture: {
                                RoundedRectangle(cornerRadius: 8).fill(Color(hex: hex(floor.floor))).frame(width: 44, height: 22)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(EdgeInsets(top: 14, leading: 16, bottom: 4, trailing: 16))
            }
            .scrollBounceBehavior(.basedOnSize)
            SideBySide {
                Button("Put back") { go(visit) }.buttonStyle(WideButton(quiet: true)).disabled(chosen == visit)
                Button("Stay here") { keep(chosen) }.buttonStyle(WideButton())
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 8)
            .safeAreaPadding(.bottom)
            .background(Look.window)
        }
        .frame(maxWidth: .infinity, maxHeight: most, alignment: .top)
    }

    private func tile<Picture: View>(_ name: String, on: Bool, width: CGFloat, action: @escaping () -> Void, @ViewBuilder picture: @escaping () -> Picture) -> some View {
        Tile(name: name, isOn: on, size: CGSize(width: width, height: 32), action: action, picture: picture)
    }

    private func go(_ next: VisitPlace) {
        guard next != chosen else { return }
        chosen = next
        show(next)
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.caption.weight(.semibold)).foregroundStyle(Look.ink2)
    }

    private func hex(_ css: String) -> UInt32 {
        UInt32(css.dropFirst(), radix: 16) ?? 0xC8C2B6
    }
}
#endif
