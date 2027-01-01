#if os(iOS) || os(macOS)
import SceneKit
import simd
import SwiftUI
import XCTest
@testable import HeronVisit

final class CastGalleryTests: XCTestCase {
    @MainActor
    func testMeetTheCastStartsWithTheCurrentPartner() {
        XCTAssertEqual(PracticeCastButton(isPresented: .constant(false)).partner, .maple)
        for member in CastMember.all {
            XCTAssertEqual(PracticeCastButton(look: member.look, isPresented: .constant(false)).partner, member.id)
        }
    }

    @MainActor
    func testBundledCastPreviewsLoadTheActualSixRigsAtBothSizes() throws {
        XCTAssertEqual(CastMember.all.map(\.id.rawValue), ["Basil", "Ember", "Iris", "Maple", "Quill", "Vesper"])
        for member in CastMember.all {
            let cast = StudioCast(look: member.look, size: .zero, immediate: true)
            guard case .ready(let puppet) = cast.presentation else {
                XCTFail("Missing practice rig for \(member.id.rawValue)")
                continue
            }
            let joints = puppet.meshes.compactMap(\.skinner).flatMap(\.bones)
            let head = try XCTUnwrap(joints.first { $0.name == "head" })
            let jaw = try XCTUnwrap(joints.first { $0.name == "jaw" })
            for size in [CGSize(width: 345, height: 214), CGSize(width: 728, height: 214)] {
                cast.fit(size)
                cast.preview = CastPreview(.listen)
                cast.step(0, still: true, level: 1)
                let start = head.simdOrientation
                let shut = jaw.simdOrientation
                for _ in 0..<30 { cast.step(1 / 60, still: false, level: 1) }
                XCTAssertEqual(simd_angle(shut.inverse * jaw.simdOrientation), 0, accuracy: 0.001)
                cast.preview = CastPreview(.turn)
                for _ in 0..<60 { cast.step(1 / 60, still: false, level: 0) }
                XCTAssertGreaterThan(simd_angle(start.inverse * head.simdOrientation), 0.2)
                cast.preview = CastPreview(.speak)
                for _ in 0..<30 { cast.step(1 / 60, still: false, level: 0) }
                XCTAssertGreaterThan(simd_angle(shut.inverse * jaw.simdOrientation), 0.005)
                cast.step(0, still: true, level: 0)
                XCTAssertEqual(simd_angle(shut.inverse * jaw.simdOrientation), 0, accuracy: 0.001)
            }
        }
    }

    @MainActor
    func testHoldingThePreviewKeepsTheSpeakingFrameAndResumesFromIt() throws {
        let member = try XCTUnwrap(CastMember.all.first { $0.id == .maple })
        let cast = StudioCast(look: member.look, size: CGSize(width: 345, height: 214), immediate: true)
        guard case .ready(let puppet) = cast.presentation else { return XCTFail("Missing Maple rig") }
        let joints = puppet.meshes.compactMap(\.skinner).flatMap(\.bones)
        let jaw = try XCTUnwrap(joints.first { $0.name == "jaw" })
        let head = try XCTUnwrap(joints.first { $0.name == "head" })
        let canvas = PracticeCanvas()
        defer { canvas.dismantle() }
        canvas.show(Rehearsal(cast: cast, motion: .rest))
        let playback = try XCTUnwrap(canvas.playback)
        cast.preview = CastPreview(.speak)
        cast.step(0, still: true, level: 0)
        let closed = jaw.simdOrientation
        var samples = 0
        playback.play { samples += 1; return 0 }
        for i in 0..<30 { playback.advance(at: Double(i) / 60) }
        let smile = jaw.simdOrientation
        let glance = head.simdOrientation
        XCTAssertGreaterThan(simd_angle(closed.inverse * smile), 0.005)
        let held = Rehearsal(cast: cast, motion: .hold)
        canvas.show(held)
        canvas.isHidden = true
        canvas.show(held)
        playback.advance(at: 30)
        canvas.isHidden = false
        canvas.show(held)
        XCTAssertEqual(samples, 30)
        XCTAssertEqual(simd_angle(smile.inverse * jaw.simdOrientation), 0, accuracy: 0.001)
        XCTAssertEqual(simd_angle(glance.inverse * head.simdOrientation), 0, accuracy: 0.001)

        playback.play { 0 }
        playback.advance(at: 90)
        let resumed = jaw.simdOrientation
        let resumedHead = head.simdOrientation
        playback.pause(holding: true)
        playback.pause()
        XCTAssertEqual(simd_angle(closed.inverse * jaw.simdOrientation), 0, accuracy: 0.001)

        cast.preview = CastPreview(.speak)
        for _ in 0..<31 { cast.step(1 / 60, still: false, level: 0) }
        XCTAssertEqual(simd_angle(resumed.inverse * jaw.simdOrientation), 0, accuracy: 0.001)
        XCTAssertEqual(simd_angle(resumedHead.inverse * head.simdOrientation), 0, accuracy: 0.001)
    }

    func testReduceMotionResetsAllPreviewPoses() {
        for mode in CastMotion.allCases {
            var preview = CastPreview(mode)
            for _ in 0..<43 { _ = preview.advance(0.016, still: false) }
            XCTAssertEqual(preview.advance(0.016, still: true), .neutral)
            XCTAssertEqual(preview.advance(.infinity, still: false), .neutral)
        }
    }
}
#endif
