#if (os(iOS) || os(macOS)) && canImport(RealityKit)
import HeronVisit
import RealityKit
import simd
import XCTest

final class OfficeMeshTests: XCTestCase {
    @MainActor
    func testOfficeWindowClearsThePlannerAndFitsOneOpening() throws {
        for style in ["lakeside", "loft"] {
            let room = RealityOffice.room(style: style, night: false)
            let shell = try XCTUnwrap(room.findEntity(named: "shell"))
            let walls = try XCTUnwrap(room.findEntity(named: "style-walls:" + style))
            let window = try XCTUnwrap(room.findEntity(named: "window:" + style))
            let vista = try XCTUnwrap(window.findEntity(named: "window-vista")).visualBounds(relativeTo: room)
            let glass = try XCTUnwrap(window.findEntity(named: "window-glass")).visualBounds(relativeTo: room)
            let panels = walls.children.map { $0.visualBounds(relativeTo: room) }
            let parts = window.children.map { $0.visualBounds(relativeTo: room) }
            let tolerance: Float = 0.001

            XCTAssertLessThanOrEqual(shell.visualBounds(relativeTo: room).max.y,
                                     walls.visualBounds(relativeTo: room).max.y + tolerance, "\(style) has a floating cord")
            let backing = shell.children.map { $0.visualBounds(relativeTo: room) }.filter {
                $0.min.x < glass.max.x && $0.max.x > glass.min.x &&
                $0.min.y < glass.max.y && $0.max.y > glass.min.y
            }
            let front = try XCTUnwrap(backing.map { $0.max.z }.max())
            XCTAssertGreaterThan(vista.min.z, front + tolerance, "\(style) has planner trim across the view")
            XCTAssertGreaterThan(glass.min.z, vista.max.z, style)
            for panel in panels where panel.max.z < 0 {
                XCTAssertGreaterThan(panel.min.z, front + tolerance, "\(style) wall intersects the planner")
                XCTAssertFalse(panel.min.x < glass.max.x - tolerance && panel.max.x > glass.min.x + tolerance &&
                               panel.min.y < glass.max.y - tolerance && panel.max.y > glass.min.y + tolerance,
                               "\(style) wall covers the glass")
            }
            for frame in parts where abs(frame.extents.z - 0.05) < tolerance {
                XCTAssertGreaterThan(frame.min.z, glass.max.z, style)
                XCTAssertGreaterThanOrEqual(frame.min.x, glass.min.x - tolerance, style)
                XCTAssertLessThanOrEqual(frame.max.x, glass.max.x + tolerance, style)
                XCTAssertGreaterThanOrEqual(frame.min.y, glass.min.y - tolerance, style)
                XCTAssertLessThanOrEqual(frame.max.y, glass.max.y + tolerance, style)
            }
            let sills = (panels + parts).filter {
                $0.extents.x >= glass.extents.x && $0.extents.y < 0.2 && abs($0.max.y - glass.min.y) < 0.2
            }
            XCTAssertEqual(sills.count, 1, style)
            XCTAssertEqual(try XCTUnwrap(sills.first).max.y, glass.min.y, accuracy: tolerance, style)
        }
    }

    @MainActor
    func testOfficeCameraStaysUnderTheCeilingAndTheScheduleCardsSitOnTheirRail() throws {
        for style in ["lakeside", "loft"] {
            let room = RealityOffice.room(style: style, night: false)
            let window = try XCTUnwrap(room.findEntity(named: "window-glass")).visualBounds(relativeTo: room)
            let vista = try XCTUnwrap(room.findEntity(named: "window-vista")).visualBounds(relativeTo: room)
            let walls = try XCTUnwrap(room.findEntity(named: "style-walls:" + style))
            let panels = walls.children.map { $0.visualBounds(relativeTo: room) }
            let ceiling = try XCTUnwrap(panels.first { $0.extents.x > window.extents.x && $0.extents.z > 11 })
            XCTAssertGreaterThan(ceiling.min.y, window.max.y)
            XCTAssertEqual(ceiling.min.y, 3.46, accuracy: 0.002, style)
            let rear = try XCTUnwrap(panels.first { panel in
                panel.extents.x > window.extents.x && panel.max.z < 0 && panel.min.y >= window.max.y - 0.001
            })
            XCTAssertEqual(rear.max.y, ceiling.min.y, accuracy: 0.002, style)
            XCTAssertGreaterThan(ceiling.max.z, 6.45)
            XCTAssertLessThan(ceiling.min.z, window.min.z)
            for edge in [window.min.x, window.max.x] {
                XCTAssertTrue(panels.contains { panel in
                    panel.extents.x < 0.2 && panel.extents.z > 11 && panel.max.y >= ceiling.min.y - 0.001
                        && (edge < 0 ? panel.max.x < edge : panel.min.x > edge)
                }, style)
            }
            XCTAssertEqual(vista.extents.x / vista.extents.y, 3, accuracy: 0.01)
            XCTAssertGreaterThan(vista.extents.y, window.extents.y)
            let rail = try XCTUnwrap(room.findEntity(named: "schedule-rail")).visualBounds(relativeTo: room)
            let dressing = try XCTUnwrap(room.findEntity(named: "dressing"))
            let cards = dressing.children.filter { $0.name == "task-card" }
            XCTAssertEqual(cards.count, 3)
            for card in cards {
                let box = card.visualBounds(relativeTo: room)
                XCTAssertEqual(box.min.z, rail.max.z, accuracy: 0.002)
                XCTAssertGreaterThan(box.min.x, rail.min.x)
                XCTAssertLessThan(box.max.x, rail.max.x)
                XCTAssertGreaterThan(box.min.y, window.max.y)
                XCTAssertLessThan(box.max.y, ceiling.min.y)
            }
        }
    }

    @MainActor
    func testLakesideKeepsRoundedSceneryWithinTriangleBudget() throws {
        let room = RealityOffice.room(style: "lakeside", night: false)
        let shell = try XCTUnwrap(room.findEntity(named: "shell"))
        let window = try XCTUnwrap(room.findEntity(named: "window:lakeside"))
        let dressing = try XCTUnwrap(room.findEntity(named: "dressing"))

        func belowPendantCords(_ part: Entity) -> Bool { part.position.y < 3 }
        func hasWindowFrameDepth(_ part: Entity) -> Bool {
            abs(part.visualBounds(relativeTo: part).extents.z - 0.05) < 0.001
        }
        let architecture = shell.children.filter { belowPendantCords($0) }
        let frame = window.children.filter { hasWindowFrameDepth($0) }
        let cards = dressing.children.filter { $0.name == "task-card" }
        XCTAssertGreaterThanOrEqual(architecture.count, 42)
        XCTAssertEqual(frame.count, 6)
        XCTAssertEqual(cards.count, 3)

        for (group, nodes) in [("shell", architecture), ("window", frame), ("cards", cards)] {
            for (index, node) in nodes.enumerated() {
                let label = "\(group) piece \(index)"
                let mesh = try XCTUnwrap(node.components[ModelComponent.self]?.mesh, label)
                let contents = mesh.contents
                var triangles = 0
                for model in contents.models {
                    let copies = max(1, contents.instances.filter { $0.model == model.id }.count)
                    for part in model.parts {
                        triangles += (part.triangleIndices?.count ?? part.positions.count) / 3 * copies
                    }
                }
                guard triangles <= 300 else {
                    XCTFail("\(label) has \(triangles) triangles, over the 300 triangle limit")
                    break
                }
                try checkRoundedBox(mesh, textured: group == "shell", label: label)
            }
        }
    }

    @MainActor
    private func checkRoundedBox(_ mesh: MeshResource, textured: Bool, label: String) throws {
        let center = mesh.bounds.center
        var volume: Float = 0
        var textureArea: Float = 0
        var hasBevel = false
        for model in mesh.contents.models {
            for part in model.parts {
                let points = Array(part.positions)
                let normals = Array(try XCTUnwrap(part.normals, label))
                let uv = part.textureCoordinates.map { Array($0) } ?? []
                let indices = part.triangleIndices?.map { Int($0) } ?? Array(points.indices)
                guard indices.count.isMultiple(of: 3), indices.allSatisfy({ points.indices.contains($0) }),
                      points.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }),
                      normals.count == points.count, normals.allSatisfy({ abs(simd_length($0) - 1) < 0.01 })
                else { return XCTFail("Invalid geometry in \(label)") }
                if textured {
                    guard uv.count == points.count, uv.allSatisfy({ $0.x.isFinite && $0.y.isFinite })
                    else { return XCTFail("Missing or invalid wood coordinates in \(label)") }
                }

                for offset in stride(from: 0, to: indices.count, by: 3) {
                    let a = indices[offset], b = indices[offset + 1], c = indices[offset + 2]
                    let face = simd_cross(points[b] - points[a], points[c] - points[a])
                    let signed = simd_dot(face, points[a] - center)
                    guard signed > 0, simd_dot(face, normals[a]) > 0,
                          simd_dot(face, normals[b]) > 0, simd_dot(face, normals[c]) > 0
                    else { return XCTFail("Bad winding or normals in \(label), triangle \(offset / 3)") }
                    volume += signed / 6
                    let n = simd_normalize(face)
                    if max(abs(n.x), abs(n.y), abs(n.z)) < 0.999 { hasBevel = true }
                    if textured {
                        let u = uv[b] - uv[a], v = uv[c] - uv[a]
                        textureArea += abs(u.x * v.y - u.y * v.x) / 2
                    }
                }
            }
        }
        XCTAssertTrue(volume.isFinite && volume > 0, label)
        XCTAssertTrue(hasBevel, "Lost rounded edges in \(label)")
        if textured {
            XCTAssertTrue(textureArea.isFinite && textureArea > 0.01, "Collapsed wood coordinates in \(label)")
        }
    }
}
#endif
