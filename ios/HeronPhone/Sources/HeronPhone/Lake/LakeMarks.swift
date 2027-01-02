import CoreGraphics
import Foundation

/// Where the name pills over the lake go. Each wants to sit above its own character. Two that want the same room, or one
/// that would cover somebody's face, move a little. Kept free of UIKit so `swift test` can run it on a Mac.
public enum LakeMarks {
    public struct Want: Equatable {
        public let id: String
        /// The middle of the pill when nothing is in its way.
        public let at: CGPoint
        public let size: CGSize
        /// It names somebody out of sight, so it belongs to the edge of the screen and may go further along it.
        public let atEdge: Bool

        public init(id: String, at: CGPoint, size: CGSize, atEdge: Bool = false) {
            self.id = id
            self.atEdge = atEdge
            self.at = at
            self.size = size
        }
    }

    /// The room kept between two pills.
    public static let gap: CGFloat = 6
    /// How far a pill may leave its character. Further away it would read as somebody else's, so when nothing nearer
    /// is free it rather covers a little.
    static let reach: CGFloat = 40
    /// How far down it may go. That is onto its own character's crest or aerial, which hides less than a pill on a face.
    static let dip: CGFloat = 16
    private static let step: CGFloat = 8

    /// Every way a pill may move, the shortest first.
    private static let moves: [CGSize] = {
        var all: [CGSize] = []
        for across in stride(from: -reach, through: reach, by: step) {
            for up in stride(from: -dip, through: reach, by: step) { all.append(CGSize(width: across, height: -up)) }
        }
        return all.filter { hypot($0.width, $0.height) <= reach }.sorted { hypot($0.width, $0.height) < hypot($1.width, $1.height) }
    }()

    /// The same for a name at the edge, where a whole team may be out of sight on one side.
    private static let edgeMoves: [CGSize] = {
        var all: [CGSize] = []
        for across in stride(from: CGFloat(-240), through: 240, by: 2 * step) {
            for up in stride(from: CGFloat(-280), through: 280, by: step) { all.append(CGSize(width: across, height: up)) }
        }
        return all.sorted { hypot($0.width, $0.height) < hypot($1.width, $1.height) }
    }()

    /// One frame of a pill gliding to where it belongs now, so it never jumps when its place changes.
    public static func glide(from shown: CGSize?, to goal: CGSize, still: Bool) -> CGSize {
        guard let shown, !still else { return goal }
        let next = CGSize(width: shown.width + (goal.width - shown.width) * 0.2, height: shown.height + (goal.height - shown.height) * 0.2)
        return hypot(next.width - goal.width, next.height - goal.height) < 0.5 ? goal : next
    }

    /// How far each pill moves from where it wants to be. The first in the list keep their places, so give the most
    /// important first. `faces` are the faces by character; a pill may touch only its own. `last` is the answer of the
    /// frame before: a pill that moved stays where it went while that is still free, so it doesn't jump back and forth.
    /// No pill goes below `floor`, where the cards and the field for a job begin.
    public static func settle(_ wants: [Want], faces: [String: CGRect], width: CGFloat, floor: CGFloat = .infinity, last: [String: CGSize] = [:]) -> [String: CGSize] {
        var taken: [CGRect] = [], moved: [String: CGSize] = [:]
        for want in wants {
            let others = faces.filter { $0.key != want.id }.map(\.value)
            func box(_ move: CGSize) -> CGRect {
                let half = want.size.width / 2
                let x = min(max(want.at.x + move.width, half + 4), max(half + 4, width - half - 4))
                let y = min(want.at.y + move.height - want.size.height / 2, floor - want.size.height)
                return CGRect(x: x - half, y: y, width: want.size.width, height: want.size.height)
            }
            func covered(_ rect: CGRect) -> CGFloat {
                let wide = rect.insetBy(dx: -gap, dy: -gap)
                return (taken.map { area(wide.intersection($0)) } + others.map { area(rect.intersection($0)) }).reduce(0, +)
            }
            var tries: [CGSize] = [.zero]
            // The screen's edge may have pushed it further than it may go by itself. That doesn't hold once there is room again.
            if let before = last[want.id], before != .zero, want.atEdge || hypot(before.width, before.height) <= reach + 0.5 { tries.append(before) }
            var best = CGSize.zero, least = CGFloat.infinity
            for move in tries + (want.atEdge ? edgeMoves : moves) {
                let over = covered(box(move))
                if over < least { (best, least) = (move, over) }
                if over == 0 { break }
            }
            let rect = box(best)
            taken.append(rect)
            // What the screen's edge took is part of the move, so the caller needs no clamp of its own.
            moved[want.id] = CGSize(width: rect.midX - want.at.x, height: rect.midY - want.at.y)
        }
        return moved
    }

    private static func area(_ rect: CGRect) -> CGFloat { rect.isNull ? 0 : rect.width * rect.height }
}
