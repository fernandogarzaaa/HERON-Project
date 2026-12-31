import SceneKit
import XCTest
@testable import HeronAvatar

/// Throwaway: prints how tall each character is by two measures.
final class ZZMeasureTests: XCTestCase {
    @MainActor func testPrintHeights() {
        for body in ["heron", "frog", "robot", "fox", "person", "owl", "bear", "rabbit", "cat", "dog", "dragon"] {
            var look = AgentLook()
            look.body = body
            for light in [true, false] {
                let actor = AvatarCharacter(look: look, light: light, now: true)
                let box = actor.node.boundingBox
                print("MEASURE \(body) light=\(light) ready=\(actor.isReady) height=\(actor.height ?? -1) boxMaxY=\(box.max.y) boxMinY=\(box.min.y) top=\(actor.model?.top ?? -1) stretch=\(actor.model?.stretch.y ?? -1) eye=\(actor.model?.eye ?? -1)")
            }
        }
    }
}
