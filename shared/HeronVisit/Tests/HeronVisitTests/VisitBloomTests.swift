#if (os(iOS) || os(macOS)) && canImport(Metal)
import HeronAvatar
@testable import HeronVisit
import RealityKit
import Metal
import XCTest

final class VisitBloomTests: XCTestCase {
    @MainActor
    func testVisitsReuseThePipelineAndKeepFinishesWithoutSurfaceHeaders() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("No Metal device") }
        let first = try XCTUnwrap(VisitShaders.postPipeline(for: device))
        XCTAssertTrue(first === VisitShaders.postPipeline(for: device))
        let available = try device.makeLibrary(source: VisitMetal.source, options: nil).functionNames
        for (name, finish) in [(VisitMetal.frostName, PBRFinish.glass), (VisitMetal.aluminumName, .anodized)] {
            let material = VisitShaders.material(color: OfficeColor(0x8493A4), finish: finish)
            if let pbr = material as? PhysicallyBasedMaterial {
                XCTAssertEqual(pbr.roughness.scale, finish.roughness, accuracy: 0.001)
                XCTAssertEqual(pbr.metallic.scale, finish.metallic, accuracy: 0.001)
                XCTAssertEqual(pbr.clearcoat.scale, finish.clearcoat, accuracy: 0.001)
                if finish == .glass {
                    guard case let .transparent(opacity) = pbr.blending else { return XCTFail("Expected glass") }
                    XCTAssertEqual(opacity.scale, finish.opacity, accuracy: 0.001)
                }
            } else {
                XCTAssertTrue(available.contains(name))
                XCTAssertTrue(material is CustomMaterial)
            }
        }
    }

    @MainActor
    func testVisitKeepsDetailInDarkFurAndLightFabric() throws {
        let (queue, pipeline) = try controls()
        for level: UInt8 in [0, 5, 12, 28, 64, 123, 185, 215, 255] {
            try draw(17, 17, to: (17, 17), queue: queue, pipeline: pipeline, gray: level)
        }
    }

    @MainActor
    func testVisitBloom() throws {
        let (queue, pipeline) = try controls()
        for (width, height) in [(1, 1), (1, 19), (23, 1), (16, 16), (37, 23)] {
            try draw(width, height, to: (width, height), queue: queue, pipeline: pipeline)
        }
        try draw(17, 31, to: (29, 19), queue: queue, pipeline: pipeline)
        try draw(37, 23, to: (37, 23), queue: queue, pipeline: pipeline, maxThreads: 64)
    }

    @MainActor
    func testVisitBloomCost() throws {
        try VisitMeasurement.requireOptIn()
        let (queue, pipeline) = try controls()
        try draw(1170, 2532, to: (1170, 2532), queue: queue, pipeline: pipeline, measure: true)
    }

    private func controls() throws -> (MTLCommandQueue, MTLComputePipelineState) {
        guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory else {
            throw XCTSkip("The texture check needs shared Metal storage")
        }
        let library = try device.makeLibrary(source: VisitMetal.source, options: nil)
        let function = try XCTUnwrap(library.makeFunction(name: VisitMetal.postName))
        let pipeline = try device.makeComputePipelineState(function: function)
        let queue = try XCTUnwrap(device.makeCommandQueue())
        return (queue, pipeline)
    }

    @MainActor
    private func draw(_ width: Int, _ height: Int, to output: (Int, Int), queue: MTLCommandQueue,
                      pipeline: MTLComputePipelineState, measure: Bool = false, maxThreads: Int = .max, gray: UInt8? = nil) throws {
        func texture(_ w: Int, _ h: Int, usage: MTLTextureUsage) throws -> MTLTexture {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: false)
            desc.usage = usage
            desc.storageMode = .shared
            return try XCTUnwrap(queue.device.makeTexture(descriptor: desc))
        }
        let (w, h) = output
        let source = try texture(width, height, usage: .shaderRead)
        let target = try texture(w, h, usage: .shaderWrite)
        var pixels = [UInt8](repeating: 255, count: 4 * width * height)
        for i in 0..<(width * height) where i % 11 != 0 {
            pixels[i * 4] = UInt8(truncatingIfNeeded: 17 * i)
            pixels[i * 4 + 1] = UInt8(truncatingIfNeeded: 13 * i)
            pixels[i * 4 + 2] = UInt8(truncatingIfNeeded: 91 * i)
        }
        if let gray {
            for i in pixels.indices where i % 4 != 3 { pixels[i] = gray }
        }
        pixels.withUnsafeBytes {
            source.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                           withBytes: $0.baseAddress!, bytesPerRow: 4 * width)
        }

        let limit = min(maxThreads, pipeline.maxTotalThreadsPerThreadgroup)
        let side = VisitMetal.postThreadgroupSide(maxThreads: limit)
        XCTAssertLessThanOrEqual(side * side, limit)
        let threads = MTLSize(width: side, height: side, depth: 1)
        let groups = MTLSize(width: (w + side - 1) / side, height: (h + side - 1) / side, depth: 1)
        var times = [Double]()
        for _ in 0..<(measure ? 50 : 1) {
            try autoreleasepool {
                let command = try XCTUnwrap(queue.makeCommandBuffer())
                let encoder = try XCTUnwrap(command.makeComputeCommandEncoder())
                encoder.setComputePipelineState(pipeline)
                encoder.setTexture(source, index: 0)
                encoder.setTexture(target, index: 1)
                encoder.dispatchThreadgroups(groups, threadsPerThreadgroup: threads)
                encoder.endEncoding()
                command.commit()
                command.waitUntilCompleted()
                if let error = command.error { throw error }
                XCTAssertEqual(command.status, .completed)
                times.append((command.gpuEndTime - command.gpuStartTime) * 1_000)
            }
        }

        var bytes = [UInt8](repeating: 0, count: 4 * h * w)
        bytes.withUnsafeMutableBytes {
            target.getBytes($0.baseAddress!, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        }
        if let gray {
            let center = ((h / 2) * w + w / 2) * 4
            for channel in 0..<3 {
                let actual = Int(bytes[center + channel])
                if gray <= 185 {
                    XCTAssertEqual(actual, Int(gray), accuracy: 2)
                } else if gray == 215 {
                    XCTAssertTrue((210...221).contains(actual))
                } else {
                    XCTAssertTrue((231...248).contains(actual))
                }
            }
        }
        func color(_ col: Int, _ row: Int) -> SIMD3<Double> {
            let i = (min(max(0, row), height - 1) * width + min(max(0, col), width - 1)) * 4
            return SIMD3(Double(pixels[i]), Double(pixels[i + 1]), Double(pixels[i + 2])) / 255
        }
        var largest = 0
        let checks = measure ? [0, w-1, w, (h/2)*w + w/2, w*h-1] : Array(0..<(w*h))
        for point in checks {
            let u = point % w, v = point / w
            let sx = u * width / w, sy = v * height / h
            var sum = SIMD3<Double>.zero, total = 0.0
            for dy in -3...3 {
                for dx in -3...3 {
                    let s = color(sx + dx, sy + dy)
                    let luma = s.x * 0.2126 + s.y * 0.7152 + s.z * 0.0722
                    let t = min(1.0, max(0.0, (luma - 0.72) / (1.15 - 0.72)))
                    let weight = exp(-0.35 * Double(dx * dx + dy * dy))
                    sum += s * (t * t * (3 - 2 * t) * weight)
                    total += weight
                }
            }
            let rgb = color(sx, sy) + sum * (0.12 / total)
            let a = (Double(u) + 0.5) / Double(w) * 2.0 - 1.0
            let b = (Double(v) + 0.5) / Double(h) * 2.0 - 1.0
            let shade = 1.0 - 0.05 * (a * a + b * b)
            for channel in 0...2 {
                let z = rgb[channel]
                let excess = max(0, z - 0.82)
                let mapped = min(0.82, z) + 0.18 * excess / (0.18 + excess)
                let gain = 1 + 0.08 * [0.06, 0.01, -0.08][channel]
                let expected = Int((min(1, mapped * shade * gain) * 255).rounded())
                largest = max(largest, abs(expected - Int(bytes[4 * point + channel])))
            }
            XCTAssertEqual(bytes[4 * point + 3], 255)
        }
        XCTAssertLessThanOrEqual(largest, 1, "\(width)x\(height) to \(w)x\(h) in \(side)x\(side) groups")
        if measure {
            let sample = try XCTUnwrap(VisitSamples(Array(times.dropFirst(9))))
            VisitMeasurement.report("bloom_1170_2532", "max_error=\(largest) warmup=9 \(sample.summary)")
        }
    }
}
#endif
