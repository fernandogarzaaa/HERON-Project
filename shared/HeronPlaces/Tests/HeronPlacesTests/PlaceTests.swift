import SwiftUI
import XCTest
@testable import HeronPlaces

final class PlaceTests: XCTestCase {
    private let book = PlaceBook.shared

    func testEverySceneIsWhole() {
        XCTAssertEqual(Set(book.scenes.keys), Set(PlaceBook.sceneOrder))
        XCTAssertEqual(Set(book.things.keys), Set(PlaceBook.thingOrder))
        XCTAssertEqual(Set(book.airs.keys), Set(PlaceBook.airOrder))
        for (id, scene) in book.scenes {
            XCTAssertEqual(scene.homes.count, 3, id)
            XCTAssertTrue(scene.homes.allSatisfy { book.homes[$0]?.isEmpty == false }, id)
            for hour in book.hours where hour != "clock" {
                XCTAssertEqual(scene.colors[hour]?.compactMap(PlaceColor.hex).count, 8, "\(id) \(hour)")
            }
            XCTAssertTrue(scene.isWater || (scene.pool != nil && scene.rim != nil), "\(id) has water for Heron to fish in")
        }
        XCTAssertTrue(book.things.values.allSatisfy { ["side", "sky"].contains($0.spot) && !$0.shapes.isEmpty })
    }

    func testAPlaceFromANewerComputerCanBeRead() throws {
        let read = { (json: String) in try JSONDecoder().decode(HeronPlace.self, from: Data(json.utf8)) }
        XCTAssertEqual(try read(#"{"scene": "volcano", "things": ["palm"]}"#), HeronPlace())
        let beach = try read(#"{"scene": "beach", "hour": "noon", "air": "ash", "things": ["dragon", "palm"], "land": null}"#)
        XCTAssertEqual([beach.scene, beach.hour, beach.air], ["beach", "clock", "none"])
        XCTAssertEqual(beach.things, ["palm"])
        XCTAssertEqual(try JSONDecoder().decode(HeronPlace.self, from: JSONEncoder().encode(beach)), beach)
    }

    /// Each leaf is four pieces, one after the other. Neighbours meet halfway between them.
    func testPalmLeavesHangTogether() throws {
        let trees = [("the tree", try XCTUnwrap(book.things["palm"]).shapes, Float(0.049)), ("the desk's tree", try XCTUnwrap(book.homes["beachdesk"]), Float(0.035))]
        for (name, shapes, thick) in trees {
            let pieces = shapes.filter { $0.kind == .ball && $0.size[1] == thick }
            XCTAssertEqual(pieces.count, 32, name)
            for leaf in stride(from: 0, to: pieces.count, by: 4) {
                for i in leaf..<leaf + 3 {
                    let a = pieces[i], b = pieces[i + 1]
                    let apart = SIMD2(b.at.x - a.at.x, b.at.z - a.at.z), half = (apart.x * apart.x + apart.y * apart.y).squareRoot() / 2
                    let end = a.at.y + half * tan(a.turn.z), start = b.at.y - half * tan(b.turn.z)
                    XCTAssertLessThan(abs(end - start), thick * 2.2, "\(name), piece \(i)")
                }
            }
        }
    }

    func testMovingAndThings() {
        var place = HeronPlace()
        XCTAssertTrue(place.isPlainLake)
        place.water = "#e58fb0"
        XCTAssertFalse(place.isPlainLake)
        let snow = place.moved(to: "snow")
        XCTAssertEqual([snow.air, snow.water], ["snow", nil])
        XCTAssertEqual(snow.moved(to: "nowhere"), snow)
        let full = snow.toggled("palm").toggled("pine").toggled("boat")
        XCTAssertEqual(full.toggled("kite"), full, "three fit")
        XCTAssertEqual(full.toggled("pine").things, ["palm", "boat"])
    }

    /// A view can be asked to draw before it has a size.
    @MainActor
    func testAPlaceWithoutASizeIsLeftOut() {
        for id in PlaceBook.sceneOrder {
            let view = Canvas { ctx, _ in
                for size in [CGSize(width: 0, height: 100), CGSize(width: 100, height: 0), .zero] {
                    PlacePainter(HeronPlace().moved(to: id), hour: "night", t: 3, horizon: 0.236).draw(ctx, size)
                }
            }.frame(width: 100, height: 100)
            XCTAssertNotNil(ImageRenderer(content: view).cgImage, id)
        }
    }

    /// Draws every scene at every hour. With HERON_PROOF_DIR set the pictures are kept.
    @MainActor
    func testEveryPictureCanBeDrawn() throws {
        let folder = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"].map { URL(fileURLWithPath: $0) }
        for id in PlaceBook.sceneOrder {
            for hour in ["dawn", "day", "dusk", "night"] {
                let place = HeronPlace().moved(to: id)
                let view = Canvas { ctx, size in PlacePainter(place, hour: hour, t: 3, horizon: 0.236).draw(ctx, size) }.overlay { PlaceAir(place.air, still: true) }.frame(width: 390, height: 844)
                let picture = try XCTUnwrap(ImageRenderer(content: view).cgImage, "\(id) \(hour)")
                XCTAssertEqual(picture.width, 390)
                #if os(macOS)
                if let folder { try NSBitmapImageRep(cgImage: picture).representation(using: .jpeg, properties: [.compressionFactor: 0.8])?.write(to: folder.appendingPathComponent("place-\(id)-\(hour).jpg")) }
                #endif
            }
        }
    }
}
