import Foundation

/// Travel and Dress-Up, kept beside the place the phone already stores for each computer.
public enum VisitStore {
    public static func visitKey(_ computer: String) -> String { "visit-\(computer)" }
    public static func wardrobeKey(_ computer: String) -> String { "wardrobe-\(computer)" }

    public static func loadVisit(computer: String, settings: UserDefaults) -> VisitPlace {
        guard let data = settings.data(forKey: visitKey(computer)),
              let visit = try? JSONDecoder().decode(VisitPlace.self, from: data) else { return .lake }
        return VisitCatalog.clean(visit)
    }

    public static func saveVisit(_ visit: VisitPlace, computer: String, settings: UserDefaults) {
        settings.set(try? JSONEncoder().encode(VisitCatalog.clean(visit)), forKey: visitKey(computer))
    }

    public static func loadWardrobe(computer: String, settings: UserDefaults) -> Wardrobe {
        guard let data = settings.data(forKey: wardrobeKey(computer)),
              let wardrobe = try? JSONDecoder().decode(Wardrobe.self, from: data) else { return Wardrobe() }
        return Wardrobe.clean(wardrobe)
    }

    public static func saveWardrobe(_ wardrobe: Wardrobe, computer: String, settings: UserDefaults) {
        settings.set(try? JSONEncoder().encode(Wardrobe.clean(wardrobe)), forKey: wardrobeKey(computer))
    }

    public static func forget(computer: String, settings: UserDefaults) {
        settings.removeObject(forKey: visitKey(computer))
        settings.removeObject(forKey: wardrobeKey(computer))
    }
}
