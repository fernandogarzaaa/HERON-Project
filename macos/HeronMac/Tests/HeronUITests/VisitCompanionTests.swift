import XCTest
import HeronCore
import HeronVisit
@testable import HeronUI

@MainActor
final class VisitCompanionTests: XCTestCase {
    func test_macLoadsTravelFinishAndFeedingFromTheDaemon() async throws {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: Date(timeIntervalSince1970: 1_795_003_200))
        client.interceptOffice { request in
            switch request {
            case .visit:
                return Data(#"{"visit":{"visit":{"kind":"office","id":"loft"},"finish":"ceramic","lastFedAt":8,"favoriteTreat":"golden-fish","fedCount":2}}"#.utf8)
            default:
                return nil
            }
        }
        let store = VisitCompanionStore(client: client)
        await store.load()
        XCTAssertNil(store.failure)
        XCTAssertEqual(store.record.visit.id, "loft")
        XCTAssertEqual(store.record.finish, .ceramic)
        XCTAssertEqual(store.record.fedCount, 2)
        XCTAssertEqual(store.wardrobe.finish, .ceramic)
    }

    func test_travelDressAndFeedWriteThroughTheDaemon() async throws {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: Date(timeIntervalSince1970: 1_795_003_200))
        let sent = SentVisit()
        client.interceptOffice { request in
            await sent.add(request)
            switch request {
            case .keepVisit(let data, _):
                let record = try JSONDecoder().decode(VisitRecord.self, from: data)
                return try JSONEncoder().encode(["visit": record])
            case .wear:
                return Data(#"{"id":"heron","name":"Heron","look":{"hat":"crown"}}"#.utf8)
            case .feed(let treat, let at):
                return Data(#"{"visit":{"visit":{"kind":"outdoor","id":"terrace"},"finish":"wood","lastFedAt":\#(at),"favoriteTreat":"\#(treat)","fedCount":1}}"#.utf8)
            default:
                return nil
            }
        }
        let store = VisitCompanionStore(client: client)
        await store.travel(VisitPlace(kind: .outdoor, id: "terrace"))
        XCTAssertEqual(store.record.visit.id, "terrace")
        var worn = StageWardrobe()
        worn.look.hat = "crown"
        worn.finish = .anodized
        await store.dress(worn)
        XCTAssertEqual(store.wardrobe.finish, .anodized)
        await store.feed(.berryTart)
        XCTAssertEqual(store.record.favoriteTreat, "berry-tart")
        XCTAssertEqual(store.wardrobe.finish, .wood)
        XCTAssertEqual(store.feedTick, 1)
        let asked = await sent.all
        XCTAssertEqual(asked.compactMap { request -> VisitChange? in
            if case let .keepVisit(_, change) = request { return change }
            return nil
        }, [.travel, .finish])
        XCTAssertTrue(asked.contains { if case .wear(agent: "heron", _) = $0 { true } else { false } })
        XCTAssertTrue(asked.contains { if case .feed = $0 { true } else { false } })
    }

    func test_aFailedLookSaveStaysVisibleAfterTheFinishIsKept() async throws {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: Date(timeIntervalSince1970: 1_795_003_200))
        client.interceptOffice { request in
            switch request {
            case .wear:
                throw CoreError.failed("the look was not saved")
            case .keepVisit(let data, _):
                let record = try JSONDecoder().decode(VisitRecord.self, from: data)
                return try JSONEncoder().encode(["visit": record])
            default:
                return nil
            }
        }
        let store = VisitCompanionStore(client: client)
        var worn = StageWardrobe()
        worn.look.hat = "crown"
        worn.finish = .anodized
        await store.dress(worn)
        XCTAssertEqual(store.failure, "the look was not saved")
        XCTAssertNotEqual(store.wardrobe.look.hat, "crown")
        XCTAssertEqual(store.wardrobe.finish, .anodized)
    }

    func test_aFailedVisitLoadSurfacesTheError() async throws {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: Date(timeIntervalSince1970: 1_795_003_200))
        client.interceptOffice { request in
            if case .visit = request { throw CoreError.failed("the computer is away") }
            return nil
        }
        let store = VisitCompanionStore(client: client)
        await store.load()
        XCTAssertEqual(store.failure, "the computer is away")
    }

    func testLiveFeedAnimatesOnceAndAnOrdinaryReloadDoesNotReplayTheLastTreat() async throws {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"))
        let store = VisitCompanionStore(client: client)
        _ = try await client.office(.feed(treat: "berry-tart", at: 1))
        await store.load()
        XCTAssertEqual(store.feedTick, 0)
        _ = try await client.office(.feed(treat: "espresso-bean", at: 2))
        await store.load(live: true)
        XCTAssertEqual(store.feedTick, 1)
        XCTAssertEqual(store.lastTreat, .espressoBean)
        await store.load(live: true)
        XCTAssertEqual(store.feedTick, 1)
        _ = try await client.office(.feed(treat: "golden-fish", at: 3))
        await store.load()
        XCTAssertEqual(store.feedTick, 1)
        XCTAssertEqual(store.record.fedCount, 3)
        await store.feed(.berryTart)
        await store.load(live: true)
        XCTAssertEqual(store.feedTick, 2)
        XCTAssertEqual(store.lastTreat, .berryTart)
    }

    func test_visitChangedReloadsTheCompanion() async throws {
        let client = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: Date(timeIntervalSince1970: 1_795_003_200))
        let loads = LoadCount()
        client.interceptOffice { request in
            if case .visit = request {
                await loads.add()
                return Data(#"{"visit":{"visit":{"kind":"office","id":"cabin"},"finish":"wood","lastFedAt":0,"favoriteTreat":"","fedCount":0}}"#.utf8)
            }
            if case .now = request {
                return Data(#"{"agents":[{"id":"heron","name":"Heron","look":{},"saved":true,"state":"idle","team":false,"outside":false}],"board":null}"#.utf8)
            }
            return nil
        }
        let office = OfficeStore(client: client)
        office.handle(CoreEvent(kind: .visitChanged))
        // The office page is not open, so a live event waits until the page watches.
        let before = await loads.value
        XCTAssertEqual(before, 0)
        let watch = Task { await office.watch() }
        try await Task.sleep(for: .milliseconds(50))
        office.handle(CoreEvent(kind: .visitChanged))
        try await Task.sleep(for: .milliseconds(80))
        watch.cancel()
        let after = await loads.value
        XCTAssertGreaterThanOrEqual(after, 1)
        XCTAssertEqual(office.visit.record.visit.id, "cabin")
    }
}

private actor SentVisit {
    private(set) var all: [OfficeRequest] = []
    func add(_ request: OfficeRequest) { all.append(request) }
}

private actor LoadCount {
    private(set) var value = 0
    func add() { value += 1 }
}
