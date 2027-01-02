#if os(iOS)
import HeronAvatar
import HeronPlaces

/// Which of the shared 3D sceneries (`PlaceScenery`) a place of the phone gets, in its own colours.
@MainActor
enum LakeScenery {
    /// A place with colours or things of the owner's own keeps its painted backdrop, which shows them.
    static func fits(_ place: HeronPlace) -> Bool { PlaceScenery.has(place.scene) && place.land == nil && place.water == nil && place.things.isEmpty }

    static func build(_ place: HeronPlace, hour: String) -> PlaceScenery.Built? {
        PlaceScenery.build(place.scene, hour: hour, colors: colors(place, hour))
    }

    /// The same as `build` and `light`, without holding up the main thread.
    static func made(_ place: HeronPlace, hour: String) async -> PlaceScenery.Made? {
        await PlaceScenery.made(place.scene, hour: hour, colors: colors(place, hour))
    }

    /// How that scenery lights whoever stands in it.
    static func light(_ place: HeronPlace, hour: String) -> PlaceScenery.Light? {
        PlaceScenery.light(place.scene, hour: hour, colors: colors(place, hour))
    }

    private static func colors(_ place: HeronPlace, _ hour: String) -> [String] {
        PlaceBook.shared.scenes[place.scene]?.colors[hour] ?? PlaceBook.shared.scenes[place.scene]?.colors["day"] ?? []
    }
}
#endif
