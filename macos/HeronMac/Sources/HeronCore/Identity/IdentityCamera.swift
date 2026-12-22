import CoreImage
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// Where a "look at this" frame comes from: the next camera frame, as a JPEG at most 1024 px on its long edge.
public protocol LookFrameSource: AnyObject, Sendable {
    /// The next frame, or nil when none came within `timeoutMs`.
    func nextJPEG(timeoutMs: Int64) async -> Data?
}

/// Identity on the camera's frames (U10): for each counted frame with exactly one face, the aligned crop's SFace embedding;
/// and, when a look was allowed, the next frame as a JPEG. Runs on the camera's queue; the frame is released when it
/// returns, and nothing is kept but the embedding numbers.
public final class IdentityCamera: LookFrameSource, @unchecked Sendable {
    public static let lookLongEdge: CGFloat = 1_024

    private let scorer: any IdentityScoring
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let lock = NSLock()
    private var waiters: [UUID: CheckedContinuation<Data?, Never>] = [:]
    /// Each one-face frame's embedding, or nil when the frame had another count or no landmarks.
    private let onFace: @Sendable (_ faces: Int, _ embedding: [Float]?, _ atMs: Int64) -> Void

    public init(scorer: any IdentityScoring, onFace: @escaping @Sendable (_ faces: Int, _ embedding: [Float]?, _ atMs: Int64) -> Void) {
        self.scorer = scorer
        self.onFace = onFace
    }

    /// The camera source's frame tap.
    public func process(_ pixels: CVPixelBuffer, faces: [VNFaceObservation]) {
        let now = HostClock.nowMs()
        let waiting = lock.withLock { () -> [CheckedContinuation<Data?, Never>] in
            defer { waiters = [:] }
            return Array(waiters.values)
        }
        if !waiting.isEmpty {
            let jpeg = Self.jpeg(pixels, context: context)
            for w in waiting { w.resume(returning: jpeg) }
        }
        guard faces.count == 1 else { return onFace(faces.count, nil, now) }
        onFace(1, embedding(pixels), now)
    }

    private func embedding(_ pixels: CVPixelBuffer) -> [Float]? {
        let request = VNDetectFaceLandmarksRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: pixels, orientation: .up, options: [:])
        guard (try? handler.perform([request])) != nil, let face = request.results?.first,
              let points = FaceAligner.points(of: face, width: CVPixelBufferGetWidth(pixels), height: CVPixelBufferGetHeight(pixels)),
              let rgb = FaceAligner.crop(pixels, points: points, context: context) else { return nil }
        return try? scorer.faceEmbedding(rgb: rgb)
    }

    public func nextJPEG(timeoutMs: Int64) async -> Data? {
        let id = UUID()
        return await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
            lock.withLock { waiters[id] = continuation }
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(Int(timeoutMs))) { [weak self] in
                guard let self else { return }
                let late = self.lock.withLock { self.waiters.removeValue(forKey: id) }
                late?.resume(returning: nil)
            }
        }
    }

    /// The frame, downscaled to at most 1024 px on its long edge, as a JPEG.
    static func jpeg(_ pixels: CVPixelBuffer, context: CIContext) -> Data? {
        var image = CIImage(cvPixelBuffer: pixels)
        let long = max(image.extent.width, image.extent.height)
        if long > lookLongEdge {
            let scale = lookLongEdge / long
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        return context.jpegRepresentation(of: image, colorSpace: CGColorSpaceCreateDeviceRGB(), options: [:])
    }
}
