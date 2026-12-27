import Foundation

/// How Travel, finish, and feeding move between the phone and a paired computer.
public enum VisitSync {
    /// A computer that cannot keep visits leaves the phone on its own copy.
    public static func fallback(local: VisitRecord, remote: VisitRecord?, failed: Bool) -> VisitRecord {
        if failed { return VisitRecord.clean(local) }
        return VisitRecord.clean(remote ?? local)
    }

    /// Looks still come from `/looks`. Finish and feeding come from the visit record.
    public static func wardrobe(look: StageWardrobe, record: VisitRecord) -> StageWardrobe {
        var next = look
        next.finish = record.finish
        return StageWardrobe.clean(next)
    }
}
