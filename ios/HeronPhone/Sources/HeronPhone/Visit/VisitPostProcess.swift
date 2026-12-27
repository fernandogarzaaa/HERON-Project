#if os(iOS) && canImport(RealityKit)
import Metal
import RealityKit

/// Bloom, ACES, and a cinematic grade on the RealityKit frame. Falls back to a blit if the compute pass cannot run.
final class VisitPostProcess {
    private var pipeline: MTLComputePipelineState?
    private var device: MTLDevice?

    func prepare(_ device: MTLDevice) {
        self.device = device
        VisitShaders.prepare()
        guard let library = try? device.makeLibrary(source: VisitMetal.source, options: nil),
              let function = library.makeFunction(name: VisitMetal.postName) else { return }
        pipeline = try? device.makeComputePipelineState(function: function)
    }

    func render(_ context: ARView.PostProcessContext) {
        guard let pipeline,
              context.sourceColorTexture.pixelFormat == context.targetColorTexture.pixelFormat || writable(context.targetColorTexture.pixelFormat),
              let encoder = context.commandBuffer.makeComputeCommandEncoder() else {
            blit(context)
            return
        }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(context.sourceColorTexture, index: 0)
        encoder.setTexture(context.targetColorTexture, index: 1)
        let w = pipeline.threadExecutionWidth
        let h = max(1, pipeline.maxTotalThreadsPerThreadgroup / w)
        let threads = MTLSize(width: w, height: h, depth: 1)
        let groups = MTLSize(
            width: (context.targetColorTexture.width + w - 1) / w,
            height: (context.targetColorTexture.height + h - 1) / h,
            depth: 1
        )
        encoder.dispatchThreadgroups(groups, threadsPerThreadgroup: threads)
        encoder.endEncoding()
    }

    private func writable(_ format: MTLPixelFormat) -> Bool {
        switch format {
        case .bgra8Unorm, .bgra8Unorm_srgb, .rgba8Unorm, .rgba8Unorm_srgb, .rgba16Float, .bgr10_xr, .rgb10a2Unorm:
            return true
        default:
            return false
        }
    }

    private func blit(_ context: ARView.PostProcessContext) {
        guard let blit = context.commandBuffer.makeBlitCommandEncoder() else { return }
        let width = min(context.sourceColorTexture.width, context.targetColorTexture.width)
        let height = min(context.sourceColorTexture.height, context.targetColorTexture.height)
        blit.copy(
            from: context.sourceColorTexture,
            sourceSlice: 0,
            sourceLevel: 0,
            sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
            sourceSize: MTLSize(width: width, height: height, depth: 1),
            to: context.targetColorTexture,
            destinationSlice: 0,
            destinationLevel: 0,
            destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0)
        )
        blit.endEncoding()
    }
}
#endif
