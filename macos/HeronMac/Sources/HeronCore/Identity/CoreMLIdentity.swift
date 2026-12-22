import CoreGraphics
import CoreImage
import CoreML
import CoreVideo
import Foundation
import Vision

/// The real scorer: the compiled `face.mlmodelc` and `voice.mlmodelc` that `packaging/macos/convert-identity-models.sh`
/// made, loaded from `Contents/Resources/identity/` (or `HERON_IDENTITY_DIR`, for tests). The package has no resource
/// bundles on purpose, so the models live in the app bundle, not in `macos/`.
public final class CoreMLIdentityScorer: IdentityScoring, @unchecked Sendable {
    public let pins: IdentityModelPins
    public let voiceMean: [Float]?
    private let face: MLModel
    private let voice: MLModel
    private let lock = NSLock()

    /// Where the models are: `HERON_IDENTITY_DIR`, else the app bundle's `identity` folder.
    public static func defaultDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        if let dir = environment["HERON_IDENTITY_DIR"], !dir.isEmpty { return URL(fileURLWithPath: dir, isDirectory: true) }
        return Bundle.main.resourceURL?.appendingPathComponent("identity", isDirectory: true)
    }

    /// Loads both models. Throws, with a sentence for Settings, when they are missing or do not load.
    public init(directory: URL) throws {
        let fm = FileManager.default
        let faceURL = directory.appendingPathComponent("face.mlmodelc"), voiceURL = directory.appendingPathComponent("voice.mlmodelc")
        guard fm.fileExists(atPath: faceURL.path), fm.fileExists(atPath: voiceURL.path) else {
            throw IdentityError("The face and voice models are not in this copy of Heron, so it can't tell who is speaking.")
        }
        guard let text = try? String(contentsOf: directory.appendingPathComponent("identity.sha256"), encoding: .utf8),
              let pins = IdentityModelPins.parse(text) else {
            throw IdentityError("The identity models' pins are missing, so Heron won't use them.")
        }
        let config = MLModelConfiguration()
        config.computeUnits = .cpuAndNeuralEngine
        do {
            face = try MLModel(contentsOf: faceURL, configuration: config)
            voice = try MLModel(contentsOf: voiceURL, configuration: config)
        } catch {
            throw IdentityError("The identity models would not load: \(error.localizedDescription)")
        }
        self.pins = pins
        voiceMean = Self.loadMean(directory.appendingPathComponent("voice_mean.json"))
    }

    static func loadMean(_ url: URL) -> [Float]? {
        guard let data = try? Data(contentsOf: url),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let mean = o["mean"] as? [NSNumber], mean.count == IdentityModelID.voiceDimension else { return nil }
        return mean.map(\.floatValue)
    }

    public func faceEmbedding(rgb: [UInt8]) throws -> [Float] {
        guard rgb.count == 112 * 112 * 3 else { throw IdentityError("A face crop must be 112 by 112.") }
        let input = try MLMultiArray(shape: [1, 3, 112, 112], dataType: .float32)
        let plane = 112 * 112
        let pointer = input.dataPointer.bindMemory(to: Float.self, capacity: 3 * plane)
        for i in 0..<plane {
            pointer[i] = Float(rgb[i * 3])
            pointer[plane + i] = Float(rgb[i * 3 + 1])
            pointer[2 * plane + i] = Float(rgb[i * 3 + 2])
        }
        return try run(face, input: "face", input)
    }

    public func voiceEmbedding(samples: [Float]) throws -> [Float] {
        let feats = KaldiFbank.features(samples)
        guard feats.count >= 50 else { throw IdentityError("Too little speech to tell whose voice it is.") }
        let frames = min(feats.count, 3_000)
        let input = try MLMultiArray(shape: [1, NSNumber(value: frames), 80], dataType: .float32)
        let pointer = input.dataPointer.bindMemory(to: Float.self, capacity: frames * 80)
        for t in 0..<frames { for m in 0..<80 { pointer[t * 80 + m] = feats[t][m] } }
        return try run(voice, input: "feats", input)
    }

    private func run(_ model: MLModel, input name: String, _ array: MLMultiArray) throws -> [Float] {
        let provider = try MLDictionaryFeatureProvider(dictionary: [name: MLFeatureValue(multiArray: array)])
        let out = try lock.withLock { try model.prediction(from: provider) }
        guard let embedding = out.featureValue(for: "embedding")?.multiArrayValue else { throw IdentityError("The model gave no embedding.") }
        return (0..<embedding.count).map { embedding[$0].floatValue }
    }
}

/// Five-point alignment to SFace's 112x112 template, as OpenCV's `FaceRecognizerSF.alignCrop` does, with the points
/// taken from Vision's landmarks: the two pupils, the nose tip and the two outer mouth corners.
public enum FaceAligner {
    /// OpenCV's destination points for a 112x112 crop (`face_recognize.cpp`).
    public static let template: [CGPoint] = [
        CGPoint(x: 38.2946, y: 51.6963), CGPoint(x: 73.5318, y: 51.5014), CGPoint(x: 56.0252, y: 71.7366),
        CGPoint(x: 41.5493, y: 92.3655), CGPoint(x: 70.7299, y: 92.2041),
    ]

    /// The similarity transform (rotation, uniform scale, translation) that best maps `from` onto `to`, by least squares
    /// (Umeyama). Nil for fewer than two points or degenerate input.
    public static func similarity(from: [CGPoint], to: [CGPoint]) -> CGAffineTransform? {
        guard from.count == to.count, from.count >= 2 else { return nil }
        let n = Double(from.count)
        let mx = from.reduce(0) { $0 + Double($1.x) } / n, my = from.reduce(0) { $0 + Double($1.y) } / n
        let ux = to.reduce(0) { $0 + Double($1.x) } / n, uy = to.reduce(0) { $0 + Double($1.y) } / n
        var a = 0.0, b = 0.0, variance = 0.0
        for (p, q) in zip(from, to) {
            let px = Double(p.x) - mx, py = Double(p.y) - my, qx = Double(q.x) - ux, qy = Double(q.y) - uy
            a += px * qx + py * qy
            b += px * qy - py * qx
            variance += px * px + py * py
        }
        guard variance > 1e-9 else { return nil }
        let c = a / variance, s = b / variance
        // x' = c*x - s*y + tx ; y' = s*x + c*y + ty
        let tx = ux - (c * mx - s * my), ty = uy - (s * mx + c * my)
        return CGAffineTransform(a: c, b: s, c: -s, d: c, tx: tx, ty: ty)
    }

    /// The five points of one Vision face, in pixel coordinates with the origin top-left, or nil without landmarks.
    public static func points(of face: VNFaceObservation, width: Int, height: Int) -> [CGPoint]? {
        guard let marks = face.landmarks, let left = marks.leftPupil, let right = marks.rightPupil,
              let nose = marks.nose, let lips = marks.outerLips else { return nil }
        let size = CGSize(width: width, height: height)
        func image(_ region: VNFaceLandmarkRegion2D) -> [CGPoint] {
            region.pointsInImage(imageSize: size).map { CGPoint(x: $0.x, y: CGFloat(height) - $0.y) }
        }
        guard let l = image(left).first, let r = image(right).first else { return nil }
        let nosePoints = image(nose), lipPoints = image(lips)
        guard let tip = nosePoints.max(by: { $0.y < $1.y }), let mouthLeft = lipPoints.min(by: { $0.x < $1.x }),
              let mouthRight = lipPoints.max(by: { $0.x < $1.x }) else { return nil }
        // Image left is the person's right eye, as in OpenCV's order (right eye, left eye, nose, right mouth, left mouth
        // from the viewer: the leftmost first).
        let (eye1, eye2) = l.x < r.x ? (l, r) : (r, l)
        return [eye1, eye2, tip, mouthLeft, mouthRight]
    }

    /// The aligned 112x112 RGB crop of `pixels`, row-major, 3 bytes per pixel. Nothing is kept.
    public static func crop(_ pixels: CVPixelBuffer, points: [CGPoint], context: CIContext) -> [UInt8]? {
        guard let transform = similarity(from: points, to: template) else { return nil }
        let height = CGFloat(CVPixelBufferGetHeight(pixels))
        // Core Image's origin is bottom-left: flip into top-left space, apply, flip into the 112 crop's bottom-left space.
        let flipIn = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: height)
        let flipOut = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 112)
        let image = CIImage(cvPixelBuffer: pixels).transformed(by: flipIn.concatenating(transform).concatenating(flipOut))
        var rgba = [UInt8](repeating: 0, count: 112 * 112 * 4)
        context.render(image, toBitmap: &rgba, rowBytes: 112 * 4, bounds: CGRect(x: 0, y: 0, width: 112, height: 112),
                       format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        var rgb = [UInt8](repeating: 0, count: 112 * 112 * 3)
        for i in 0..<(112 * 112) {
            rgb[i * 3] = rgba[i * 4]
            rgb[i * 3 + 1] = rgba[i * 4 + 1]
            rgb[i * 3 + 2] = rgba[i * 4 + 2]
        }
        return rgb
    }
}
