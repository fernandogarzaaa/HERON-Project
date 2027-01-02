import CoreGraphics
import XCTest
@testable import HeronPhone

final class LakeMarksTests: XCTestCase {
    private func boxes(_ wants: [LakeMarks.Want], _ moved: [String: CGSize]) -> [String: CGRect] {
        Dictionary(uniqueKeysWithValues: wants.map { want in
            let move = moved[want.id] ?? .zero
            return (want.id, CGRect(x: want.at.x + move.width - want.size.width / 2, y: want.at.y + move.height - want.size.height / 2, width: want.size.width, height: want.size.height))
        })
    }

    /// The lake as the small phone shows it in demo mode: the robot's work sat on the frog's face, and the names touched.
    func testNoPillCoversAnotherPillOrSomeoneElsesFace() {
        let wants = [
            LakeMarks.Want(id: "heron", at: CGPoint(x: 230, y: 478), size: CGSize(width: 62, height: 31)),
            .init(id: "willow", at: CGPoint(x: 124, y: 430), size: CGSize(width: 92, height: 35)),
            .init(id: "reed", at: CGPoint(x: 290, y: 362), size: CGSize(width: 146, height: 31)),
            .init(id: "mango", at: CGPoint(x: 372, y: 445), size: CGSize(width: 130, height: 31)),
        ]
        let faces = ["heron": CGRect(x: 180, y: 520, width: 130, height: 130), "willow": CGRect(x: 78, y: 455, width: 90, height: 90),
                     "reed": CGRect(x: 258, y: 400, width: 62, height: 62), "mango": CGRect(x: 372, y: 500, width: 70, height: 70)]
        let moved = LakeMarks.settle(wants, faces: faces, width: 460), now = boxes(wants, moved)
        for (id, box) in now {
            XCTAssertGreaterThanOrEqual(box.minX, 4, id)
            XCTAssertLessThanOrEqual(box.maxX, 456, id)
            for (other, theirs) in now where other != id { XCTAssertFalse(box.intersects(theirs), "\(id) covers the pill of \(other)") }
            for (other, face) in faces where other != id { XCTAssertFalse(box.intersects(face), "\(id) covers the face of \(other)") }
            XCTAssertLessThanOrEqual(hypot(moved[id]!.width, moved[id]!.height), 40.5, "\(id) left its character")
        }
        XCTAssertEqual(moved["heron"], .zero, "The first pill keeps its place")
    }

    func testAPillWithNoFreePlaceNearbyStaysCloseAndCoversALittle() {
        let wants = [LakeMarks.Want(id: "heron", at: CGPoint(x: 200, y: 300), size: CGSize(width: 60, height: 31))]
        let wall = ["reed": CGRect(x: 0, y: 0, width: 400, height: 600)]
        let moved = LakeMarks.settle(wants, faces: wall, width: 400)["heron"]!
        XCTAssertLessThanOrEqual(hypot(moved.width, moved.height), 40.5)
    }

    func testAPillGlidesToANewPlaceAndArrives() {
        var shown = LakeMarks.glide(from: .zero, to: CGSize(width: 0, height: -40), still: false)
        XCTAssertEqual(shown.height, -8, accuracy: 0.01, "The first frame is a small step, not a jump")
        for _ in 0..<60 { shown = LakeMarks.glide(from: shown, to: CGSize(width: 0, height: -40), still: false) }
        XCTAssertEqual(shown, CGSize(width: 0, height: -40))
        XCTAssertEqual(LakeMarks.glide(from: .zero, to: CGSize(width: 0, height: -40), still: true), CGSize(width: 0, height: -40), "With Reduce Motion it is simply there")
        XCTAssertEqual(LakeMarks.glide(from: nil, to: CGSize(width: 12, height: 0), still: false), CGSize(width: 12, height: 0), "A new pill starts in its place")
    }

    /// On the demo lake the robot's work touched the frog's face. Going up sent it into the frog's own pill, which then
    /// fled too. A small step down is the shorter way.
    func testAPillDipsALittleBeforeItPushesAnotherAway() {
        let wants = [LakeMarks.Want(id: "mango", at: CGPoint(x: 323, y: 384), size: CGSize(width: 134, height: 31)),
                     .init(id: "reed", at: CGPoint(x: 248, y: 318), size: CGSize(width: 140, height: 31))]
        let faces = ["reed": CGRect(x: 228, y: 348, width: 40, height: 36), "mango": CGRect(x: 310, y: 410, width: 80, height: 80)]
        let moved = LakeMarks.settle(wants, faces: faces, width: 393)
        XCTAssertEqual(moved["reed"], .zero, "The frog's pill has room and stays")
        XCTAssertLessThanOrEqual(hypot(moved["mango"]!.width, moved["mango"]!.height), 24)
    }

    func testAPillWithRoomStaysWhereItWants() {
        let wants = [LakeMarks.Want(id: "heron", at: CGPoint(x: 200, y: 300), size: CGSize(width: 60, height: 31)),
                     .init(id: "willow", at: CGPoint(x: 80, y: 200), size: CGSize(width: 70, height: 31))]
        XCTAssertEqual(LakeMarks.settle(wants, faces: [:], width: 400), ["heron": .zero, "willow": .zero])
    }

    func testAPillThatMovedStaysThereWhileThatIsFree() {
        let wants = [LakeMarks.Want(id: "heron", at: CGPoint(x: 200, y: 300), size: CGSize(width: 60, height: 31)),
                     .init(id: "reed", at: CGPoint(x: 210, y: 290), size: CGSize(width: 80, height: 31))]
        let first = LakeMarks.settle(wants, faces: [:], width: 400)
        XCTAssertNotEqual(first["reed"], .zero)
        // The camera drifted. Going left would now be shorter, but the pill keeps the side it chose.
        let drifted = [wants[0], LakeMarks.Want(id: "reed", at: CGPoint(x: 140, y: 290), size: wants[1].size)]
        XCTAssertEqual(LakeMarks.settle(drifted, faces: [:], width: 400, last: first)["reed"], first["reed"])
    }

    /// Zoomed in, six agents were out of sight behind one corner, and their names went under the cards.
    func testNamesAtTheEdgeStackAboveTheCards() {
        let wants = (0..<6).map { LakeMarks.Want(id: "\($0)", at: CGPoint(x: 60, y: 676), size: CGSize(width: 90, height: 31), atEdge: true) }
        let all = Array(boxes(wants, LakeMarks.settle(wants, faces: [:], width: 393, floor: 690)).values)
        for (i, box) in all.enumerated() {
            XCTAssertLessThanOrEqual(box.maxY, 690)
            for other in all[(i + 1)...] { XCTAssertFalse(box.intersects(other)) }
        }
    }

    func testAPillTheEdgePushedAsideComesBackToItsCharacter() {
        let want = LakeMarks.Want(id: "reed", at: CGPoint(x: 385, y: 300), size: CGSize(width: 177, height: 31))
        let first = LakeMarks.settle([want], faces: [:], width: 393)
        XCTAssertLessThan(first["reed"]!.width, -70)
        let slid = LakeMarks.Want(id: "reed", at: CGPoint(x: 220, y: 300), size: want.size)
        let mango = ["mango": CGRect(x: 145, y: 290, width: 20, height: 20)]
        XCTAssertLessThanOrEqual(abs(LakeMarks.settle([slid], faces: mango, width: 393, last: first)["reed"]!.width), 40)
    }
}
