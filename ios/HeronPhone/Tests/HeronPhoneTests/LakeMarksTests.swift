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
            XCTAssertLessThanOrEqual(hypot(moved[id]!.width, moved[id]!.height), 140, "\(id) left its character")
        }
        XCTAssertEqual(moved["heron"], .zero, "The first pill keeps its place")
    }

    func testAPillWithRoomStaysWhereItWants() {
        let wants = [LakeMarks.Want(id: "heron", at: CGPoint(x: 200, y: 300), size: CGSize(width: 60, height: 31)),
                     .init(id: "willow", at: CGPoint(x: 80, y: 200), size: CGSize(width: 70, height: 31))]
        XCTAssertEqual(LakeMarks.settle(wants, faces: [:], width: 400), ["heron": .zero, "willow": .zero])
    }

    func testAPillThatMovedStaysThereWhileThatIsFree() {
        let wants = [LakeMarks.Want(id: "heron", at: CGPoint(x: 200, y: 300), size: CGSize(width: 60, height: 31)),
                     .init(id: "reed", at: CGPoint(x: 210, y: 304), size: CGSize(width: 80, height: 31))]
        let first = LakeMarks.settle(wants, faces: [:], width: 400)
        XCTAssertNotEqual(first["reed"], .zero)
        // The camera drifted. Going left would now be shorter, but the pill keeps the side it chose.
        let drifted = [wants[0], LakeMarks.Want(id: "reed", at: CGPoint(x: 150, y: 304), size: wants[1].size)]
        XCTAssertEqual(LakeMarks.settle(drifted, faces: [:], width: 400, last: first)["reed"], first["reed"])
    }
}
