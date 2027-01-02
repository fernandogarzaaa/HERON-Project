#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import Foundation
import RealityKit

/// The other agents on an outdoor floor, who stand around the main one (`VisitCrowd`). They come in one after another, so the
/// floor itself is there at once.
@MainActor
public final class VisitMates {
    public struct Mate {
        public let guest: VisitGuest
        public let acting: VisitActing
        public let figure: Entity
        /// How tall it is, with hat and ears.
        public let top: Float
    }

    public private(set) var guests: [VisitGuest] = []
    public private(set) var all: [String: Mate] = [:]
    private var seats: [String: Int] = [:]
    private var arriving: Task<Void, Never>?
    private weak var root: Entity?
    private var kind = VisitPlace.Kind.outdoor
    private var still = false
    public var isHidden = false { didSet { for mate in all.values { mate.figure.isEnabled = !isHidden } } }

    public init() {}
    deinit { arriving?.cancel() }

    public func seat(_ next: [VisitGuest]) {
        let next = Array(next.prefix(VisitCrowd.most))
        guard next != guests else { return }
        guests = next
        seats = VisitCrowd.seats(next.map(\.id), kept: seats)
        for (id, mate) in all {
            guard let guest = next.first(where: { $0.id == id }), guest.wardrobe == mate.guest.wardrobe else {
                mate.figure.removeFromParent()
                all[id] = nil
                continue
            }
            mate.acting.typing = guest.isBusy
        }
        guard arriving == nil, absent != nil else { return }
        arriving = Task { [weak self] in
            while let guest = self?.absent {
                await VisitActing.prepare(guest.wardrobe)
                await Task.yield()
                // Whoever was sent away meanwhile does not come in.
                guard self?.absent == guest else { continue }
                self?.welcome(guest)
            }
            self?.arriving = nil
        }
    }

    /// Everyone stands in this scene now.
    public func move(to root: Entity, kind: VisitPlace.Kind, still: Bool) {
        (self.root, self.kind, self.still) = (root, kind, still)
        for mate in all.values { stand(mate) }
    }

    public func reduceMotion(_ still: Bool) {
        self.still = still
        for mate in all.values { mate.acting.reduceMotion(still) }
    }

    public func tick(_ dt: Float) {
        if !isHidden { for mate in all.values { mate.acting.tick(dt: dt, voice: 0) } }
    }

    public func spot(of id: String) -> VisitCrowd.Spot? {
        let spots = VisitCrowd.spots(kind)
        guard let seat = seats[id], spots.indices.contains(seat) else { return nil }
        return spots[seat]
    }

    /// Whose figure this is.
    public func who(_ hit: Entity?) -> String? { all.values.first { $0.acting.isFigure(hit) }?.guest.id }

    private var absent: VisitGuest? { guests.first { all[$0.id] == nil } }

    private func welcome(_ guest: VisitGuest) {
        let acting = VisitActing(), figure = acting.makeFigure(guest.wardrobe)
        figure.name = "guest:" + guest.id
        figure.isEnabled = !isHidden
        let mate = Mate(guest: guest, acting: acting, figure: figure, top: Self.height(of: figure))
        all[guest.id] = mate
        stand(mate)
    }

    private func stand(_ mate: Mate) {
        guard let root, let spot = spot(of: mate.guest.id) else { return }
        root.addChild(mate.figure)
        mate.acting.place(mate.figure, at: spot, from: Float((seats[mate.guest.id] ?? 0) + 1) * 1.7)
        mate.acting.typing = guests.first { $0.id == mate.guest.id }?.isBusy ?? false
        mate.acting.reduceMotion(still)
    }

    /// Hat and ears included.
    public static func height(of figure: Entity) -> Float {
        let top = figure.visualBounds(relativeTo: figure).max.y * figure.scale.y
        return top.isFinite ? min(max(top, 0.8), 2) : 1.3
    }
}
#endif
