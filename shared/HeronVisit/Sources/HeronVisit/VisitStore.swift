import Foundation

/// Travel, Dress-Up, and feeding, kept beside the place the phone already stores for each computer.
public enum VisitStore {
    public static func visitKey(_ computer: String) -> String { "visit-\(computer)" }
    public static func wardrobeKey(_ computer: String) -> String { "wardrobe-\(computer)" }
    public static func careKey(_ computer: String) -> String { "care-\(computer)" }

    public static func loadVisit(computer: String, settings: UserDefaults) -> VisitPlace {
        guard let data = settings.data(forKey: visitKey(computer)),
              let visit = try? JSONDecoder().decode(VisitPlace.self, from: data) else { return .lake }
        return VisitCatalog.clean(visit)
    }

    public static func saveVisit(_ visit: VisitPlace, computer: String, settings: UserDefaults) {
        settings.set(try? JSONEncoder().encode(VisitCatalog.clean(visit)), forKey: visitKey(computer))
    }

    public static func loadWardrobe(computer: String, settings: UserDefaults) -> StageWardrobe {
        guard let data = settings.data(forKey: wardrobeKey(computer)),
              let wardrobe = try? JSONDecoder().decode(StageWardrobe.self, from: data) else { return StageWardrobe() }
        return StageWardrobe.clean(wardrobe)
    }

    public static func saveWardrobe(_ wardrobe: StageWardrobe, computer: String, settings: UserDefaults) {
        settings.set(try? JSONEncoder().encode(StageWardrobe.clean(wardrobe)), forKey: wardrobeKey(computer))
    }

    public static func loadCare(computer: String, settings: UserDefaults) -> VisitCare {
        guard let data = settings.data(forKey: careKey(computer)),
              let care = try? JSONDecoder().decode(VisitCare.self, from: data) else { return VisitCare() }
        return VisitCare.clean(care)
    }

    public static func saveCare(_ care: VisitCare, computer: String, settings: UserDefaults) {
        settings.set(try? JSONEncoder().encode(VisitCare.clean(care)), forKey: careKey(computer))
    }

    public static func loadRecord(computer: String, settings: UserDefaults) -> VisitRecord {
        VisitRecord(visit: loadVisit(computer: computer, settings: settings), finish: loadWardrobe(computer: computer, settings: settings).finish, care: loadCare(computer: computer, settings: settings))
    }

    public static func saveRecord(_ record: VisitRecord, computer: String, settings: UserDefaults) {
        let clean = VisitRecord.clean(record)
        saveVisit(clean.visit, computer: computer, settings: settings)
        var wardrobe = loadWardrobe(computer: computer, settings: settings)
        wardrobe.finish = clean.finish
        saveWardrobe(wardrobe, computer: computer, settings: settings)
        saveCare(clean.care, computer: computer, settings: settings)
    }

    public static func forget(computer: String, settings: UserDefaults) {
        settings.removeObject(forKey: visitKey(computer))
        settings.removeObject(forKey: wardrobeKey(computer))
        settings.removeObject(forKey: careKey(computer))
    }
}
