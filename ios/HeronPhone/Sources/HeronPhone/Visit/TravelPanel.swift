#if os(iOS)
import SwiftUI

/// Take Heron to a Mobile Office room or an outdoor floor. The lake stays one tap away.
struct TravelPanel: View {
    let visit: VisitPlace
    let show: (VisitPlace) -> Void
    let keep: (VisitPlace) -> Void
    @State private var chosen: VisitPlace

    init(visit: VisitPlace, show: @escaping (VisitPlace) -> Void, keep: @escaping (VisitPlace) -> Void) {
        (self.visit, self.show, self.keep) = (visit, show, keep)
        _chosen = State(initialValue: visit)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelHead("Take it somewhere", chosen.title)
            title("Lake")
            PanelRow {
                Tile(name: "Lake", isOn: chosen.kind == .lake, size: CGSize(width: 104, height: 88)) { go(.lake) } picture: {
                    Image(systemName: "water.waves").font(.title).foregroundStyle(Look.accent)
                }
            }
            title("Mobile Office")
            PanelRow {
                ForEach(VisitCatalog.offices) { room in
                    Tile(name: room.name, isOn: chosen.kind == .office && chosen.id == room.id, size: CGSize(width: 112, height: 96)) {
                        go(VisitPlace(kind: .office, id: room.id))
                    } picture: {
                        Image(systemName: "building.2").font(.title2).foregroundStyle(Look.ink)
                    }
                }
            }
            title("Outdoor floors")
            PanelRow {
                ForEach(VisitCatalog.outdoors) { floor in
                    Tile(name: floor.name, isOn: chosen.kind == .outdoor && chosen.id == floor.id, size: CGSize(width: 112, height: 96)) {
                        go(VisitPlace(kind: .outdoor, id: floor.id))
                    } picture: {
                        RoundedRectangle(cornerRadius: 10).fill(Color(hex: hex(floor.floor))).frame(width: 54, height: 36)
                    }
                }
            }
            SideBySide {
                Button("Put back") { go(visit) }.buttonStyle(WideButton(quiet: true)).disabled(chosen == visit)
                Button("Stay here") { keep(chosen) }.buttonStyle(WideButton())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func go(_ next: VisitPlace) {
        guard next != chosen else { return }
        chosen = next
        show(next)
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.subheadline.weight(.semibold)).foregroundStyle(Look.ink2)
    }

    private func hex(_ css: String) -> UInt32 {
        UInt32(css.dropFirst(), radix: 16) ?? 0xC8C2B6
    }
}
#endif
