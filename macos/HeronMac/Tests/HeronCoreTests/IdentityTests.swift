import CoreImage
import CoreVideo
import XCTest
@testable import HeronCore

/// The Python side of the identity models (packaging/macos/identity/convert.py) and the Swift side must agree: the same
/// fbank, the same face alignment, the same embeddings. The reference file and the compiled models come from the macOS
/// conversion run; without them those tests skip and say why.
enum IdentityFixtures {
    static let root: URL = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url
    }()
    static let reference = root.appendingPathComponent("macos/HeronMac/Tests/HeronCoreTests/Fixtures/identity-reference.json")
    static let models = root.appendingPathComponent("packaging/macos/identity", isDirectory: true)

    static func loadReference() throws -> [String: Any] {
        guard let data = try? Data(contentsOf: reference) else {
            throw XCTSkip("No identity-reference.json yet: it is written by packaging/macos/convert-identity-models.sh on the macOS runner.")
        }
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// convert.py `test_waveform(seconds, seed)`: three sines and a slow swell, computed in Double, stored as Float.
    static func testWaveform(seconds: Double = 2.0, seed: Int = 0) -> [Float] {
        let n = Int(seconds * 16_000)
        let f = [220.0 + 40.0 * Double(seed), 470.0 + 15.0 * Double(seed), 1330.0]
        return (0..<n).map { i in
            let t = Double(i) / 16_000
            var x = 0.30 * sin(2 * .pi * f[0] * t) + 0.20 * sin(2 * .pi * f[1] * t) + 0.05 * sin(2 * .pi * f[2] * t)
            x *= 0.6 + 0.4 * sin(2 * .pi * 0.5 * t)
            return Float(x)
        }
    }

    /// convert.py `test_face(seed)` as interleaved RGB bytes, row-major (what `faceEmbedding(rgb:)` takes).
    static func testFace(seed: Int = 0) -> [UInt8] {
        var rgb = [UInt8](repeating: 0, count: 112 * 112 * 3)
        let s = Double(seed)
        for y in 0..<112 {
            for x in 0..<112 {
                let dx = Double(x), dy = Double(y)
                let r = 127.5 + 127.5 * sin((dx + 3 * s) / 9.0)
                let g = 127.5 + 127.5 * cos((dy - 2 * s) / 11.0)
                let b = 127.5 + 127.5 * sin((dx + dy + 5 * s) / 13.0)
                let i = (y * 112 + x) * 3
                // numpy's round() is round-half-to-even.
                rgb[i] = UInt8(r.rounded(.toNearestOrEven))
                rgb[i + 1] = UInt8(g.rounded(.toNearestOrEven))
                rgb[i + 2] = UInt8(b.rounded(.toNearestOrEven))
            }
        }
        return rgb
    }

    static func floats(_ any: Any?) -> [Float]? { (any as? [NSNumber])?.map(\.floatValue) }
}

final class FbankTests: XCTestCase {
    func test_fbankShapeAndMeanNormalisation() {
        let feats = KaldiFbank.features(IdentityFixtures.testWaveform())
        // snip_edges: 1 + (32000 - 400) / 160 frames.
        XCTAssertEqual(feats.count, 198)
        XCTAssertTrue(feats.allSatisfy { $0.count == 80 })
        for m in [0, 40, 79] {
            let mean = feats.map { Double($0[m]) }.reduce(0, +) / Double(feats.count)
            XCTAssertEqual(mean, 0, accuracy: 1e-3, "bin \(m) is mean-normalised over the utterance")
        }
        XCTAssertTrue(KaldiFbank.features([Float](repeating: 0, count: 399)).isEmpty, "shorter than one window")
    }

    func test_fbankMatchesPythonReference() throws {
        let reference = try IdentityFixtures.loadReference()
        let voice = try XCTUnwrap(reference["voice"] as? [String: Any])
        let want = try XCTUnwrap((voice["fbank"] as? [[NSNumber]])?.map { $0.map(\.floatValue) })
        let got = KaldiFbank.features(IdentityFixtures.testWaveform())
        XCTAssertEqual(got.count, want.count)
        var worst: Float = 0
        for (a, b) in zip(got, want) { for (x, y) in zip(a, b) { worst = max(worst, abs(x - y)) } }
        XCTAssertLessThan(worst, 0.05, "largest difference from torchaudio's kaldi.fbank: \(worst)")
        XCTAssertGreaterThan(Embedding.cosine(got.flatMap { $0 }, want.flatMap { $0 }), 0.9999)
    }
}

final class IdentityAlignmentTests: XCTestCase {
    func test_similarityMapsTemplateOntoItself() throws {
        let t = try XCTUnwrap(FaceAligner.similarity(from: FaceAligner.template, to: FaceAligner.template))
        XCTAssertEqual(t.a, 1, accuracy: 1e-9)
        XCTAssertEqual(t.b, 0, accuracy: 1e-9)
        XCTAssertEqual(t.tx, 0, accuracy: 1e-9)
        XCTAssertEqual(t.ty, 0, accuracy: 1e-9)
    }

    func test_similarityRecoversScaleAndRotation() throws {
        // The template, rotated by 20 degrees, scaled 3x and moved: the inverse maps it back exactly.
        let angle = 20.0 * .pi / 180
        let forward = CGAffineTransform(a: 3 * cos(angle), b: 3 * sin(angle), c: -3 * sin(angle), d: 3 * cos(angle), tx: 140, ty: 90)
        let seen = FaceAligner.template.map { $0.applying(forward) }
        let back = try XCTUnwrap(FaceAligner.similarity(from: seen, to: FaceAligner.template))
        for (p, q) in zip(seen, FaceAligner.template) {
            let r = p.applying(back)
            XCTAssertEqual(r.x, q.x, accuracy: 1e-6)
            XCTAssertEqual(r.y, q.y, accuracy: 1e-6)
        }
        XCTAssertNil(FaceAligner.similarity(from: [CGPoint(x: 1, y: 1), CGPoint(x: 1, y: 1)], to: Array(FaceAligner.template.prefix(2))))
    }

    /// The crop must come out upright and unmirrored: the image's top-left stays the crop's top-left.
    func test_cropKeepsOrientation() throws {
        let size = 400
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, size, size, kCVPixelFormatType_32BGRA, nil, &buffer)
        let pixels = try XCTUnwrap(buffer)
        CVPixelBufferLockBaseAddress(pixels, [])
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixels)).assumingMemoryBound(to: UInt8.self)
        let rowBytes = CVPixelBufferGetBytesPerRow(pixels)
        // Rows from the top: red above y = 200, blue below; green only left of x = 200.
        for y in 0..<size {
            for x in 0..<size {
                let p = base + y * rowBytes + x * 4
                p[0] = y < 200 ? 0 : 255     // B
                p[1] = x < 200 ? 255 : 0     // G
                p[2] = y < 200 ? 255 : 0     // R
                p[3] = 255
            }
        }
        CVPixelBufferUnlockBaseAddress(pixels, [])
        // A face twice the template's size at (100, 100), top-left origin: crop (cx, cy) shows source (100 + 2cx, 100 + 2cy).
        let points = FaceAligner.template.map { CGPoint(x: 100 + 2 * $0.x, y: 100 + 2 * $0.y) }
        let rgb = try XCTUnwrap(FaceAligner.crop(pixels, points: points, context: CIContext(options: [.workingColorSpace: NSNull()])))
        func pixel(_ x: Int, _ y: Int) -> (r: UInt8, g: UInt8, b: UInt8) {
            let i = (y * 112 + x) * 3
            return (rgb[i], rgb[i + 1], rgb[i + 2])
        }
        let topLeft = pixel(10, 10), topRight = pixel(100, 10), bottomLeft = pixel(10, 100)
        XCTAssertGreaterThan(topLeft.r, 200, "top stays top")
        XCTAssertGreaterThan(topLeft.g, 200, "left stays left")
        XCTAssertLessThan(topRight.g, 50, "right stays right")
        XCTAssertGreaterThan(bottomLeft.b, 200, "bottom stays bottom")
        XCTAssertLessThan(bottomLeft.r, 50)
    }

    func test_pinsParseIdentitySha256() throws {
        // The file convert-identity-models.sh writes: compiled folders first, then the inputs.
        let text = """
        \(String(repeating: "1", count: 64))  face.mlmodelc
        \(String(repeating: "2", count: 64))  voice.mlmodelc
        \(String(repeating: "3", count: 64))  voice_mean.json
        \(String(repeating: "4", count: 64))  speech/dev-clean.tar.gz
        \(String(repeating: "5", count: 64))  onnx/face_recognition_sface_2021dec.onnx
        short  voice.mlmodelc
        """
        let pins = try XCTUnwrap(IdentityModelPins.parse(text))
        XCTAssertEqual(pins.faceSHA256, String(repeating: "1", count: 64))
        XCTAssertEqual(pins.voiceSHA256, String(repeating: "2", count: 64))
        XCTAssertEqual(pins.voiceMeanSHA256, String(repeating: "3", count: 64))
    }
}

/// The compiled Core ML models against the ONNX originals' outputs on the same inputs.
final class CoreMLIdentityTests: XCTestCase {
    private func scorer() throws -> CoreMLIdentityScorer {
        guard FileManager.default.fileExists(atPath: IdentityFixtures.models.appendingPathComponent("face.mlmodelc").path) else {
            throw XCTSkip("No compiled identity models in packaging/macos/identity yet.")
        }
        return try CoreMLIdentityScorer(directory: IdentityFixtures.models)
    }

    func test_faceEmbeddingMatchesOnnx() throws {
        let reference = try IdentityFixtures.loadReference()
        let want = try XCTUnwrap(IdentityFixtures.floats((reference["face"] as? [String: Any])?["expected"]))
        let got = try scorer().faceEmbedding(rgb: IdentityFixtures.testFace())
        XCTAssertEqual(got.count, IdentityModelID.faceDimension)
        XCTAssertGreaterThanOrEqual(Embedding.cosine(got, want), 0.999)
    }

    /// End to end: Swift's fbank, then the Core ML voice model, against torchaudio's fbank and the ONNX model.
    func test_voiceEmbeddingMatchesOnnx() throws {
        let reference = try IdentityFixtures.loadReference()
        let want = try XCTUnwrap(IdentityFixtures.floats((reference["voice"] as? [String: Any])?["expected"]))
        let scorer = try scorer()
        let got = try scorer.voiceEmbedding(samples: IdentityFixtures.testWaveform())
        XCTAssertEqual(got.count, IdentityModelID.voiceDimension)
        XCTAssertGreaterThanOrEqual(Embedding.cosine(got, want), 0.995)
        XCTAssertEqual(scorer.voiceMean?.count, IdentityModelID.voiceDimension, "the centering mean ships with the models")
    }
}
