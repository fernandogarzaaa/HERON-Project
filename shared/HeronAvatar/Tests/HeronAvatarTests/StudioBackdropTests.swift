import XCTest
import CoreGraphics
import ImageIO
import Metal
import SceneKit
import UniformTypeIdentifiers
@testable import HeronAvatar

@MainActor
final class StudioBackdropTests: XCTestCase {
    private func editorStage() -> AvatarStage {
        let stage = AvatarStage(look: AgentLook(), mood: .idle, framing: .full, light: false, now: true)
        XCTAssertTrue(stage.prepareStudio())
        return stage
    }

    private func sets(_ stage: AvatarStage) -> [String] {
        stage.scene.rootNode.childNodes.compactMap(\.name).filter { $0.hasPrefix("sweep-") }
    }

    func testTheLookEditorStandsTheCharacterOnASweepInTheAppearancesColours() {
        let stage = editorStage()
        XCTAssertEqual(sets(stage), [], "a still picture for a list keeps its clear background")
        XCTAssertTrue(stage.studioBackdrop(dark: false))
        XCTAssertFalse(stage.studioBackdrop(dark: false), "the same set is not built twice")
        XCTAssertEqual(sets(stage), ["sweep-light"])
        XCTAssertTrue(stage.studioBackdrop(dark: true))
        XCTAssertEqual(sets(stage), ["sweep-dark"])
    }

    func testTheSetCanBeSwitchedOff() {
        AvatarStage.studioSet = false
        defer { AvatarStage.studioSet = true }
        let stage = editorStage()
        XCTAssertFalse(stage.studioBackdrop(dark: false))
        XCTAssertEqual(sets(stage), [])
    }

    /// The editor's preview as it was (a flat gradient and an ellipse behind a clear picture) and on the sweep, in light and dark.
    func test_renderTheLookEditorsSet() throws {
        guard let path = ProcessInfo.processInfo.environment["HERON_PROOF_DIR"], !path.isEmpty else { throw XCTSkip("HERON_PROOF_DIR is not set") }
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no graphics chip to draw with") }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let renderer = SCNRenderer(device: device, options: nil)
        renderer.autoenablesDefaultLighting = false
        let size = CGSize(width: 640, height: 720)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        defer { AvatarStage.studioSet = true }
        for dark in [false, true] {
            for (phase, set) in [("before", false), ("after", true)] {
                AvatarStage.studioSet = set
                let stage = editorStage()
                stage.studioBackdrop(dark: dark)
                stage.fit(size)
                stage.step(2, still: true)
                renderer.scene = stage.scene
                renderer.pointOfView = stage.camera
                let drawn = renderer.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X)
                #if canImport(AppKit)
                let character = try XCTUnwrap(drawn.cgImage(forProposedRect: nil, context: nil, hints: nil))
                #else
                let character = try XCTUnwrap(drawn.cgImage)
                #endif
                let sheet = try XCTUnwrap(CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                if !set {
                    // The old editor drew these in SwiftUI, behind the clear 3D view.
                    let colors = [CGColor(srgbRed: 0.97, green: 0.91, blue: 0.81, alpha: 1), CGColor(srgbRed: 0.69, green: 0.78, blue: 0.77, alpha: 1)]
                    let fall = try XCTUnwrap(CGGradient(colorsSpace: space, colors: colors as CFArray, locations: [0, 1]))
                    sheet.drawLinearGradient(fall, start: CGPoint(x: 0, y: size.height), end: CGPoint(x: size.width, y: 0), options: [])
                    sheet.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.17))
                    sheet.fillEllipse(in: CGRect(x: size.width / 2 - 116, y: size.height * 0.08 - 13, width: 232, height: 26))
                }
                sheet.draw(character, in: CGRect(origin: .zero, size: size))
                let name = "studio-\(dark ? "dark" : "light")-\(phase).png"
                let file = try XCTUnwrap(CGImageDestinationCreateWithURL(dir.appendingPathComponent(name) as CFURL, UTType.png.identifier as CFString, 1, nil))
                CGImageDestinationAddImage(file, try XCTUnwrap(sheet.makeImage()), nil)
                XCTAssertTrue(CGImageDestinationFinalize(file))
            }
        }
    }
}
