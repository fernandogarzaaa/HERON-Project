import simd
import HeronAvatar

/// Points with one exact type, so the compiler never has to guess it in the middle of a sum.
func v2(_ x: Float, _ y: Float) -> SIMD2<Float> { SIMD2<Float>(x, y) }
func v3(_ x: Float, _ y: Float, _ z: Float) -> SIMD3<Float> { SIMD3<Float>(x, y, z) }

/// Where an agent can be: at a desk, at the table, on the mat or somewhere to rest.
public struct OfficeSpot: Equatable {
    var at: SIMD2<Float>
    var yaw: Float
    var sits = false
    /// Where one stands before sitting down here.
    var from: SIMD2<Float>
    /// What one does here while free.
    var pose: OfficePose = .stand

    /// The same for the same place after the room was changed.
    var key = ""

    init(_ spot: OfficeBuilt.Spot) {
        at = v2(spot.x, spot.z)
        yaw = spot.yaw
        sits = spot.sit
        from = v2(spot.from[0], spot.from[1])
        pose = spot.how.flatMap(OfficePose.init(rawValue:)) ?? (spot.sit ? .sit : .stand)
        key = spot.key
    }

    init(_ desk: OfficeBuilt.Desk) {
        at = v2(desk.x, desk.z)
        yaw = desk.yaw
        sits = true
        from = v2(desk.from[0], desk.from[1])
        pose = .sit
        key = desk.key
    }
}

/// Ways round the furniture: A* over the room's own grid of 25 cm squares, then the corners cut.
struct OfficePaths {
    private let step: Float = 0.25
    private let low: SIMD2<Float>
    private let columns: Int
    private let rows: Int
    private let shut: [Bool]

    init(_ grid: OfficeBuilt.Grid) {
        low = v2(grid.x0, grid.z0)
        columns = grid.w
        rows = grid.h
        shut = grid.shut.map { $0 != 0 }
    }

    func isOpen(_ p: SIMD2<Float>) -> Bool {
        let c = cell(p)
        return !shut[c.1 * columns + c.0]
    }

    private func cell(_ p: SIMD2<Float>) -> (Int, Int) {
        let i = Int(((p.x - low.x) / step).rounded(.down)), j = Int(((p.y - low.y) / step).rounded(.down))
        return (min(columns - 1, max(0, i)), min(rows - 1, max(0, j)))
    }

    private func centre(_ k: Int) -> SIMD2<Float> {
        low + v2(Float(k % columns) + 0.5, Float(k / columns) + 0.5) * step
    }

    /// The nearest open cell.
    private func open(near p: SIMD2<Float>) -> Int? {
        let c = cell(p), own = c.1 * columns + c.0
        if !shut[own] { return own }
        return shut.indices.filter { !shut[$0] }.min {
            simd_distance_squared(centre($0), p) < simd_distance_squared(centre($1), p)
        }
    }

    private func clear(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Bool {
        let n = max(1, Int((simd_distance(a, b) / 0.1).rounded(.up)))
        return (0...n).allSatisfy { isOpen(a + (b - a) * (Float($0) / Float(n))) }
    }

    /// The corners to walk through, the last one next to `to`. Empty when there is no way.
    func way(from: SIMD2<Float>, to: SIMD2<Float>) -> [SIMD2<Float>] {
        guard let start = open(near: from), let end = open(near: to) else { return [] }
        var cost = Array(repeating: Float.infinity, count: shut.count)
        var previous = Array(repeating: -1, count: shut.count)
        var waiting = [start]
        let goal = centre(end)
        cost[start] = 0
        while !waiting.isEmpty {
            var best = 0, bestCost = Float.infinity
            for (i, k) in waiting.enumerated() {
                let guess = cost[k] + simd_distance(centre(k), goal) / step
                if guess < bestCost { bestCost = guess; best = i }
            }
            let k = waiting.remove(at: best)
            if k == end { break }
            let i = k % columns, j = k / columns
            for dj in -1...1 {
                for di in -1...1 where di != 0 || dj != 0 {
                    let x = i + di, z = j + dj
                    guard x >= 0, z >= 0, x < columns, z < rows, !shut[z * columns + x] else { continue }
                    if di != 0 && dj != 0 && (shut[j * columns + x] || shut[z * columns + i]) { continue }
                    let n = z * columns + x
                    let c = cost[k] + (di != 0 && dj != 0 ? 1.41421 : 1)
                    if c < cost[n] - 0.0001 {
                        cost[n] = c
                        previous[n] = k
                        if !waiting.contains(n) { waiting.append(n) }
                    }
                }
            }
        }
        guard end == start || previous[end] != -1 else { return [] }
        var cells: [SIMD2<Float>] = []
        var k = end
        while k != -1 { cells.append(centre(k)); k = previous[k] }
        cells.reverse()
        var corners: [SIMD2<Float>] = []
        var i = 0
        while i < cells.count - 1 {
            var j = cells.count - 1
            while j > i + 1 && !clear(cells[i], cells[j]) { j -= 1 }
            corners.append(cells[j])
            i = j
        }
        return corners
    }
}
