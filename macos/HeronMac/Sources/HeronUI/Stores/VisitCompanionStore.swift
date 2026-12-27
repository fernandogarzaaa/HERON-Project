import Foundation
import HeronCore
import HeronVisit
import Observation

/// Travel, Dress-Up finish, and feeding for the Mac office. The daemon keeps the same record the phone reads.
@MainActor
@Observable
public final class VisitCompanionStore {
    public let client: any CoreClientProtocol
    public private(set) var record = VisitRecord()
    public var wardrobe = StageWardrobe()
    public private(set) var failure: String?
    public var feedTick = 0
    public var lastTreat: VisitTreat?

    public init(client: any CoreClientProtocol) {
        self.client = client
    }

    public func load() async {
        do {
            let data = try await client.office(.visit)
            let home = try JSONDecoder().decode(VisitHome.self, from: data)
            record = VisitRecord.clean(home.visit)
            wardrobe.finish = record.finish
            failure = nil
        } catch is CancellationError {
        } catch {
            failure = describe(error)
        }
    }

    public func keep(_ next: VisitRecord) async {
        let clean = VisitRecord.clean(next)
        record = clean
        wardrobe.finish = clean.finish
        do {
            let data = try JSONEncoder().encode(clean)
            let answer = try await client.office(.keepVisit(data))
            record = VisitRecord.clean(try JSONDecoder().decode(VisitHome.self, from: answer).visit)
            wardrobe.finish = record.finish
            failure = nil
        } catch {
            failure = describe(error)
        }
    }

    public func travel(_ visit: VisitPlace) async {
        var next = record
        next.visit = VisitCatalog.clean(visit)
        await keep(next)
    }

    public func dress(_ next: StageWardrobe) async {
        wardrobe = StageWardrobe.clean(next)
        var wearFailure: String?
        do {
            _ = try await client.office(.wear(agent: "heron", wardrobe.look))
        } catch {
            wearFailure = describe(error)
        }
        var record = self.record
        record.finish = wardrobe.finish
        await keep(record)
        if let wearFailure { failure = wearFailure }
    }

    public func feed(_ treat: VisitTreat) async {
        lastTreat = treat
        feedTick += 1
        do {
            let answer = try await client.office(.feed(treat: treat.rawValue, at: Date().timeIntervalSince1970))
            record = VisitRecord.clean(try JSONDecoder().decode(VisitHome.self, from: answer).visit)
            failure = nil
        } catch {
            failure = describe(error)
        }
    }
}

private struct VisitHome: Decodable {
    var visit: VisitRecord
}
