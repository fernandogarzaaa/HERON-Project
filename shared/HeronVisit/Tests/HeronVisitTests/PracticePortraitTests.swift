#if os(iOS) || os(macOS)
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import HeronAvatar
import Metal
import SceneKit
import XCTest
@testable import HeronVisit

final class PracticePortraitTests: XCTestCase {
    private let panels = [CGSize(width: 345, height: 214), CGSize(width: 760, height: 214)]

    @MainActor
    private func fox() -> StudioCast {
        var look = AgentLook()
        look.body = "fox"
        return StudioCast(look: look, size: .zero, immediate: true)
    }

    @MainActor
    func testVesperFillsThePracticePanelWithoutClippingTheEars() throws {
        let cast = fox()
        let lens = try XCTUnwrap(cast.camera.camera)
        let bounds = cast.node.boundingBox
        let base = Float(bounds.min.y)
        let height = Float(bounds.max.y) - base
        XCTAssertGreaterThan(height, 0)

        for size in panels {
            cast.fit(size)
            let slope = tan(Float(lens.fieldOfView) * .pi / 360)
            let vertical = lens.projectionDirection == .vertical ? slope : slope * Float(size.height / size.width)
            func distanceFromTop(_ fraction: Float) -> Float {
                let point = cast.camera.simdConvertPosition([0, base + fraction * height, 0], from: cast.node)
                let depth = -point.z
                XCTAssertTrue((lens.zNear...lens.zFar).contains(Double(depth)), "\(size)")
                return 0.5 - point.y / (2 * depth * vertical)
            }

            // The chin sits 70.2% of the way up Vesper's standing pose.
            let ear = distanceFromTop(1)
            let chin = distanceFromTop(0.702)
            XCTAssertGreaterThanOrEqual(ear, 0.02, "\(size)")
            XCTAssertLessThanOrEqual(chin, 1, "\(size)")
            XCTAssertGreaterThanOrEqual(chin - ear, 0.48, "\(size)")
            XCTAssertLessThanOrEqual(chin - ear, 0.76, "\(size)")
        }
    }

    @MainActor
    func testVespersMuzzleRetainsDetailInTheStudyLight() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Rendering the practice portrait requires Metal.")
        }
        let cast = fox()
        guard case .ready = cast.presentation else { return XCTFail("Vesper failed to load") }
        let renderer = SCNRenderer(device: device, options: nil)
        renderer.autoenablesDefaultLighting = false
        renderer.scene = cast.scene
        renderer.pointOfView = cast.camera
        for size in panels {
            cast.fit(size)
            SCNTransaction.flush()
            let frame = renderer.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X)
            #if os(macOS)
            let image = try XCTUnwrap(frame.cgImage(forProposedRect: nil, context: nil, hints: nil))
            #else
            let image = try XCTUnwrap(frame.cgImage)
            #endif
            // Size the crop by panel height to exclude the bright window on both screens.
            let h = CGFloat(image.height)
            let cheeks = CGRect(x: CGFloat(image.width) / 2 - h / 4, y: 3 * h / 8, width: h / 2, height: h / 4)
            let face = try XCTUnwrap(image.cropping(to: cheeks.integral))
            let exposure = try measureExposure(face)
            XCTAssertLessThan(exposure.nearWhite, 0.01, "\(size)")
            XCTAssertGreaterThan(exposure.mean, 60, "\(size)")
            XCTAssertLessThan(exposure.mean, 210, "\(size)")
        }
    }

    @MainActor
    func testEmbersKnittedHornKeepsHighlightDetailOnThePhone() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Rendering the practice portrait requires Metal.")
        }
        var look = AgentLook()
        look.body = "dragon"
        let size = CGSize(width: 1110, height: 642)
        let cast = StudioCast(look: look, size: size, immediate: true)
        guard case .ready = cast.presentation else { return XCTFail("Ember failed to load") }
        let renderer = SCNRenderer(device: device, options: nil)
        renderer.autoenablesDefaultLighting = false
        renderer.scene = cast.scene
        renderer.pointOfView = cast.camera
        SCNTransaction.flush()
        let frame = renderer.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X)
        #if os(macOS)
        let image = try XCTUnwrap(frame.cgImage(forProposedRect: nil, context: nil, hints: nil))
        #else
        let image = try XCTUnwrap(frame.cgImage)
        #endif
        let region = CGRect(x: 659, y: 72, width: 91, height: 112)
        let horn = try XCTUnwrap(image.cropping(to: region))
        let light = try measureExposure(horn)
        XCTAssertLessThan(light.nearWhite, 0.005)
        XCTAssertGreaterThan(light.mean, 130)
        XCTAssertLessThan(light.mean, 215)
    }

    private func measureExposure(_ image: CGImage) throws -> (mean: Double, nearWhite: Double) {
        let count = image.width * image.height
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        var rgba = [UInt8](repeating: 0, count: 4 * count)
        try rgba.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: image.width, height: image.height,
                                                  bitsPerComponent: 8, bytesPerRow: 4 * image.width,
                                                  space: space, bitmapInfo: format))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        var total = 0.0
        var white = 0
        for i in stride(from: 0, to: rgba.count, by: 4) {
            let r = rgba[i], g = rgba[i + 1], b = rgba[i + 2]
            total += 0.2126 * Double(r) + 0.7152 * Double(g) + 0.0722 * Double(b)
            if min(r, g, b) > 249 { white += 1 }
        }
        return (total / Double(count), Double(white) / Double(count))
    }
}
#endif
