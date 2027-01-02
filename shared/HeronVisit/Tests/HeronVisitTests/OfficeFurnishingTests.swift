#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import HeronVisit
import RealityKit
import simd
import XCTest

final class OfficeFurnishingTests: XCTestCase {
    @MainActor
    func testShelvesHaveFullWidthBoardsSeatedBetweenBothSides() throws {
        let room = RealityOffice.room(style: "lakeside", night: false)
        let shelf = try XCTUnwrap(room.findEntity(named: "bookcase"))
        let sides = shelf.children.filter { $0.name == "upright" }.map {
            $0.visualBounds(relativeTo: shelf)
        }.sorted { $0.center.x < $1.center.x }
        let boards = shelf.children.filter { $0.name == "shelf" }
        XCTAssertEqual(sides.count, 2)
        XCTAssertGreaterThanOrEqual(boards.count, 2)
        let left = try XCTUnwrap(sides.first), right = try XCTUnwrap(sides.last)
        for board in boards {
            let bounds = board.visualBounds(relativeTo: shelf)
            XCTAssertEqual(bounds.min.x, left.max.x, accuracy: 0.003)
            XCTAssertEqual(bounds.max.x, right.min.x, accuracy: 0.003)
            XCTAssertGreaterThan(bounds.extents.y, 0.03)
            XCTAssertGreaterThan(bounds.min.y, left.min.y)
            XCTAssertLessThan(bounds.max.y, right.max.y)
            let mesh = try XCTUnwrap(board.components[ModelComponent.self]?.mesh)
            let points = mesh.contents.models.flatMap { model in
                model.parts.flatMap { Array($0.positions) }
            }
            for x in [mesh.bounds.min.x, mesh.bounds.max.x] {
                let end = points.filter { abs($0.x - x) < 0.003 }
                let front = try XCTUnwrap(end.map { $0.z }.max())
                let back = try XCTUnwrap(end.map { $0.z }.min())
                XCTAssertGreaterThan(front - back, 0.8 * mesh.bounds.extents.z)
            }
        }
    }

    @MainActor
    func testLoungeHasFourFeetOnTheFloorAndContinuousSupportUnderTheCushions() throws {
        let room = RealityOffice.room(style: "lakeside", night: false)
        let sofa = try XCTUnwrap(room.findEntity(named: "sofa"))
        let base = try XCTUnwrap(sofa.findEntity(named: "seat-frame")).visualBounds(relativeTo: sofa)
        let feet = sofa.children.filter { $0.name == "foot" }
        XCTAssertEqual(feet.count, 4)
        for foot in feet {
            let bounds = foot.visualBounds(relativeTo: sofa)
            XCTAssertEqual(foot.visualBounds(relativeTo: room).min.y, 0.02, accuracy: 0.002)
            XCTAssertEqual(bounds.max.y, base.min.y, accuracy: 0.002)
            XCTAssertLessThan(abs(bounds.center.x), base.extents.x / 2)
            XCTAssertLessThan(abs(bounds.center.z), base.extents.z / 2)
        }
        let seats = sofa.children.filter { $0.name == "seat-cushion" }
        XCTAssertEqual(seats.count, 2)
        for seat in seats {
            let bounds = seat.visualBounds(relativeTo: sofa)
            XCTAssertEqual(bounds.min.y, base.max.y, accuracy: 0.002)
            XCTAssertGreaterThan(bounds.extents.x, 0.5)
            XCTAssertGreaterThan(bounds.extents.z, 0.5)
        }
        let chair = try XCTUnwrap(room.findEntity(named: "reading-chair")).visualBounds(relativeTo: room)
        XCTAssertEqual(chair.min.y, 0.02, accuracy: 0.003)
        XCTAssertGreaterThan(chair.extents.y, 0.75)
        XCTAssertLessThan(chair.max.x, -0.35)
        XCTAssertGreaterThan(sofa.visualBounds(relativeTo: room).min.x, 0.65)
    }

    @MainActor
    func testLetterFloatsAboveTheFreeCornerOfTheDeskAndRemainsSelectable() throws {
        let room = RealityOffice.interactiveRoom(style: "lakeside", night: false)
        let desk = try XCTUnwrap(room.findEntity(named: "hero-desk"))
        let letter = try XCTUnwrap(desk.findEntity(named: "paper_airplane"))
        let lamp = try XCTUnwrap(desk.findEntity(named: "desk_lamp")).visualBounds(relativeTo: desk)
        let bounds = letter.visualBounds(relativeTo: desk)
        let tabletop = try XCTUnwrap(desk.findEntity(named: "tabletop")).visualBounds(relativeTo: desk)
        XCTAssertGreaterThan(bounds.min.y - 0.035, tabletop.max.y)
        XCTAssertLessThan(bounds.max.y + 0.035, 0.96)
        XCTAssertLessThan(bounds.max.x, tabletop.max.x)
        XCTAssertLessThan(bounds.max.z, tabletop.max.z)
        XCTAssertGreaterThan(bounds.min.z, lamp.max.z)
        XCTAssertFalse(try XCTUnwrap(letter.components[CollisionComponent.self]).shapes.isEmpty)
    }

    @MainActor
    func testNightOfficeRugHasContactAtEachDeskLegAndNoneInTheGap() throws {
        let room = RealityOffice.room(style: "lakeside", night: true)
        let desk = try XCTUnwrap(room.findEntity(named: "walnut-desk"))
        let rug = try XCTUnwrap(room.findEntity(named: "woven-rug")).visualBounds(relativeTo: room)
        let legs = desk.children.filter { $0.visualBounds(relativeTo: desk).extents.y > 0.4 }
        func contacts(_ node: Entity) -> [Entity] {
            if node.name == "furniture-shadow" { return [node] }
            return node.children.flatMap { contacts($0) }
        }
        let pads = contacts(room).filter { abs($0.position(relativeTo: room).y - rug.max.y) < 0.002 }
        XCTAssertEqual(legs.count, 4)
        XCTAssertEqual(pads.count, legs.count)
        for leg in legs {
            let foot = leg.visualBounds(relativeTo: desk)
            XCTAssertEqual(leg.visualBounds(relativeTo: room).min.y, rug.max.y, accuracy: 0.001)
            let pad = try XCTUnwrap(pads.first {
                let center = $0.position(relativeTo: desk)
                return abs(center.x - foot.center.x) < 0.001 && abs(center.z - foot.center.z) < 0.001
            })
            XCTAssertGreaterThan(pad.position(relativeTo: room).y, rug.max.y)
            let size = pad.visualBounds(relativeTo: desk).extents
            let diagonal = simd_length(SIMD2(foot.extents.x, foot.extents.z))
            XCTAssertEqual(size.x * 0.25, diagonal, accuracy: 0.002)
            XCTAssertEqual(size.z * 0.1875, diagonal, accuracy: 0.002)
        }
    }

    @MainActor
    func testDeskAndPropsRestOnTheirSupportingSurfaces() throws {
        let room = RealityOffice.interactiveRoom(style: "lakeside", night: false)
        let desk = try XCTUnwrap(room.findEntity(named: "walnut-desk"))
        let tabletop = try XCTUnwrap(desk.children.map { $0.visualBounds(relativeTo: room).max.y }.max())
        let mug = try XCTUnwrap(room.findEntity(named: "coffee_mug"))
        let laptop = try XCTUnwrap(room.findEntity(named: "macbook"))
        XCTAssertEqual(mug.visualBounds(relativeTo: room).min.y, tabletop, accuracy: 0.003)
        XCTAssertEqual(laptop.visualBounds(relativeTo: room).min.y, tabletop, accuracy: 0.003)
        let rug = try XCTUnwrap(room.findEntity(named: "woven-rug")).visualBounds(relativeTo: room)
        XCTAssertEqual(desk.visualBounds(relativeTo: room).min.y, rug.max.y, accuracy: 0.002)
        XCTAssertEqual(rug.min.y, 0.02, accuracy: 0.002)
        let screen = try XCTUnwrap(laptop.findEntity(named: "screen"))
        let lid = try XCTUnwrap(laptop.findEntity(named: "lid"))
        XCTAssertGreaterThan(screen.visualBounds(relativeTo: laptop).max.z,
                             lid.visualBounds(relativeTo: laptop).max.z - 0.01)
        XCTAssertEqual(screen.visualBounds(relativeTo: laptop).center.z,
                       lid.visualBounds(relativeTo: laptop).center.z, accuracy: 0.01)
        let mesh = try XCTUnwrap(screen.components[ModelComponent.self]?.mesh)
        let uv = mesh.contents.models.flatMap { model in
            model.parts.flatMap { $0.textureCoordinates.map { Array($0) } ?? [] }
        }
        let u = uv.map { $0.x }, v = uv.map { $0.y }
        XCTAssertGreaterThan(try XCTUnwrap(u.max()) - XCTUnwrap(u.min()), 0.95)
        XCTAssertGreaterThan(try XCTUnwrap(v.max()) - XCTUnwrap(v.min()), 0.95)
        let coffee = try XCTUnwrap(mug.findEntity(named: "coffee-surface")).visualBounds(relativeTo: mug)
        let cup = mug.visualBounds(relativeTo: mug)
        XCTAssertGreaterThan(coffee.extents.z, cup.extents.z * 0.80)
        XCTAssertLessThan(coffee.extents.z, cup.extents.z)
        XCTAssertLessThan(coffee.max.y, cup.max.y)
        XCTAssertGreaterThan(coffee.max.y, cup.max.y - 0.1 * cup.extents.y)
    }

    @MainActor
    func testWindowHasARecessedViewBetweenThePlannerAndGlassAtDayAndNight() throws {
        // The cut-out landscape, which a device that can't draw the 3D place still gets.
        RealityOffice.realLook = false
        defer { RealityOffice.realLook = true }
        for style in VisitCatalog.officeOrder {
            let room = RealityOffice.room(style: style, night: style != "lakeside")
            let window = try XCTUnwrap(room.findEntity(named: "window:" + style))
            let vista = try XCTUnwrap(window.findEntity(named: "window-vista")).visualBounds(relativeTo: room)
            let glass = try XCTUnwrap(window.findEntity(named: "window-glass")).visualBounds(relativeTo: room)
            let view = try XCTUnwrap(window.findEntity(named: "window-landscape")).visualBounds(relativeTo: room)
            XCTAssertGreaterThan(view.extents.z, 0.12, style)
            XCTAssertGreaterThan(view.min.z, vista.max.z, style)
            XCTAssertLessThan(view.max.z, glass.min.z, style)
            XCTAssertLessThan(view.min.y, glass.max.y, style)
            XCTAssertGreaterThan(view.max.y, glass.min.y, style)
            XCTAssertNil(window.findEntity(named: "window-landscape")?.components[CollisionComponent.self])
        }
    }
}
#endif
