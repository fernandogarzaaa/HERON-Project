import Foundation
import HeronPlaces
import Observation

/// Whether a panel is still there when something it asked for arrives.
@MainActor
final class PanelLife {
    private(set) var isOver = false
    func end() { isOver = true }
}

/// The place that is tried in the panel. Something made from words only comes in while the panel is open and nothing else was chosen since.
@MainActor
@Observable
final class PlaceTrial {
    private(set) var place: HeronPlace
    @ObservationIgnored let life = PanelLife()

    init(_ place: HeronPlace) { self.place = place }

    /// False when it is that place already.
    func go(_ next: HeronPlace) -> Bool {
        guard next != place else { return false }
        place = next
        return true
    }

    /// What could not be done, for the owner to read. Nil when nothing came of it.
    func imagine(_ make: (HeronPlace) async -> ImaginedPlace?, show: (HeronPlace) -> Void) async -> String? {
        let before = place
        guard let made = await make(before), !life.isOver else { return nil }
        guard place == before else { return "You changed the place meanwhile, so it stays as you chose it." }
        if go(made.place) { show(made.place) }
        return made.note ?? ""
    }
}
