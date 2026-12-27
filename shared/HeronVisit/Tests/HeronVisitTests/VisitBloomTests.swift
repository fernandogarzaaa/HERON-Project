#if (os(iOS) || os(macOS)) && canImport(Metal)
import HeronVisit
import Metal
import XCTest

final class VisitBloomTests: XCTestCase {
    @MainActor
    func testVisitBloom() throws {
        let (queue, pipeline) = try controls()
        try draw(37, 23, to: (37, 23), queue: queue, pipeline: pipeline)
        try draw(17, 31, to: (29, 19), queue: queue, pipeline: pipeline)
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
                      pipeline: MTLComputePipelineState, measure: Bool = false) throws {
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
        pixels.withUnsafeBytes {
            source.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                           withBytes: $0.baseAddress!, bytesPerRow: 4 * width)
        }

        let x = pipeline.threadExecutionWidth
        let y = max(1, pipeline.maxTotalThreadsPerThreadgroup / x)
        let threads = MTLSize(width: x, height: y, depth: 1)
        let groups = MTLSize(width: (w + x - 1) / x, height: (h + y - 1) / y, depth: 1)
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
        func color(_ col: Int, _ row: Int) -> SIMD3<Double> {
            let i = (min(max(0, row), height - 1) * width + min(max(0, col), width - 1)) * 4
            return SIMD3(Double(pixels[i]), Double(pixels[i + 1]), Double(pixels[i + 2])) / 255
        }
        // The reference blurs only highlights. Include borders, partial thread groups and scaled output.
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
            let rgb = (color(sx, sy) + sum * (0.32 / total)) * 1.02
            let a = (Double(u) + 0.5) / Double(w) * 2.0 - 1.0
            let b = (Double(v) + 0.5) / Double(h) * 2.0 - 1.0
            let shade = 1.0 - 0.12 * (a * a + b * b)
            for channel in 0...2 {
                let z = rgb[channel]
                let mapped = min(1, z * (2.51 * z + 0.03) / (z * (2.43 * z + 0.59) + 0.14))
                let gain = 1 + 0.22 * [0.06, 0.01, -0.08][channel]
                let expected = Int((min(1, mapped * shade * gain) * 255).rounded())
                largest = max(largest, abs(expected - Int(bytes[4 * point + channel])))
            }
            XCTAssertEqual(bytes[4 * point + 3], 255)
        }
        XCTAssertLessThanOrEqual(largest, 1)
        if measure {
            let sample = try XCTUnwrap(VisitSamples(Array(times.dropFirst(9))))
            VisitMeasurement.report("bloom_1170_2532", "max_error=\(largest) warmup=9 \(sample.summary)")
        }
    }
}
#endif
