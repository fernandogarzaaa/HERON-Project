#if os(iOS)
import HeronAvatar
import HeronPlaces

/// Which of the shared 3D sceneries (`PlaceScenery`) a place of the phone gets, in its own colours.
@MainActor
enum LakeScenery {
    /// A place with colours or things of the owner's own keeps its painted backdrop, which shows them.
    static func fits(_ place: HeronPlace) -> Bool { PlaceScenery.has(place.scene) && place.land == nil && place.water == nil && place.things.isEmpty }

    /// Names a place at an hour. Empty for a place that is painted.
    static func key(_ place: HeronPlace, hour: String) -> String { fits(place) ? place.scene + "/" + hour : "" }

    /// The place, and how it lights whoever stands in it.
    static func build(_ place: HeronPlace, hour: String) -> PlaceScenery.Made? {
        let colors = self.colors(place, hour)
        guard let built = PlaceScenery.build(place.scene, hour: hour, colors: colors) else { return nil }
        return PlaceScenery.Made(built: built, light: PlaceScenery.light(place.scene, hour: hour, colors: colors))
    }

    /// The same, built away from the main thread. nil for a place that is painted.
    static func made(_ place: HeronPlace, hour: String) async -> PlaceScenery.Made? {
        guard fits(place) else { return nil }
        return await PlaceScenery.made(place.scene, hour: hour, colors: colors(place, hour))
    }

    private static func colors(_ place: HeronPlace, _ hour: String) -> [String] {
        PlaceBook.shared.scenes[place.scene]?.colors[hour] ?? PlaceBook.shared.scenes[place.scene]?.colors["day"] ?? []
    }
}
#endif
