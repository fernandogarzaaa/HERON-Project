#if os(iOS)
import HeronAvatar
import HeronPlaces

/// Which of the shared 3D sceneries (`PlaceScenery`) a place of the phone gets, in its own colours.
@MainActor
enum LakeScenery {
    /// A place with colours or things of the owner's own keeps its painted backdrop, which shows them.
    static func fits(_ place: HeronPlace) -> Bool { PlaceScenery.has(place.scene) && place.land == nil && place.water == nil && place.things.isEmpty }

    static func build(_ place: HeronPlace, hour: String) -> PlaceScenery.Built? {
        let colors = PlaceBook.shared.scenes[place.scene]?.colors[hour] ?? PlaceBook.shared.scenes[place.scene]?.colors["day"] ?? []
        return PlaceScenery.build(place.scene, hour: hour, colors: colors)
    }
}
#endif
