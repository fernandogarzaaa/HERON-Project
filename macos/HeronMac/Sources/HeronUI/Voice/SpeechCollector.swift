import AVFoundation
import Foundation

/// The iPhone app is built from this file too.
///
/// Collects the buffers one `AVSpeechSynthesizer.write` call produces, as 24 kHz mono samples. The utterance is done
/// when the delegate hears it finish: on recent macOS the last buffer holds one frame, not the empty one documented.
final class SpeechCollector: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    private static let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!
    /// A voice that never says it is done must not hold up everything queued behind it.
    private static let patience: TimeInterval = 120

    private let lock = NSLock()
    private var continuation: CheckedContinuation<[Float], Error>?
    private var samples: [Float] = []
    private var finished = false
    private var cancelled = false
    private var synthesizer: AVSpeechSynthesizer?
    private var converter: AVAudioConverter?

    func begin(_ next: CheckedContinuation<[Float], Error>) {
        lock.lock()
        let already = cancelled
        if !already { continuation = next }
        lock.unlock()
        if already { next.resume(throwing: CancellationError()) }
    }

    /// On the main thread, where the synthesizer is at home. The caller builds it, after checking that it may. Without
    /// `voice` the system picks one.
    func speak(_ text: String, with synthesizer: AVSpeechSynthesizer, voice: AVSpeechSynthesisVoice? = nil) {
        lock.lock()
        let skip = cancelled || finished
        lock.unlock()
        if skip { return }
        synthesizer.delegate = self
        lock.lock()
        self.synthesizer = synthesizer
        lock.unlock()
        let utterance = AVSpeechUtterance(string: text)
        if let voice { utterance.voice = voice }
        synthesizer.write(utterance) { [self] buffer in
            self.add(buffer)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.patience) { [self] in
            self.finish(error: nil)
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        finish(error: nil)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        finish(error: CancellationError())
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let synthesizer = self.synthesizer
        lock.unlock()
        DispatchQueue.main.async { synthesizer?.stopSpeaking(at: .immediate) }
        finish(error: CancellationError())
    }

    private func add(_ buffer: AVAudioBuffer) {
        guard let pcm = buffer as? AVAudioPCMBuffer else { return }
        if pcm.frameLength == 0 {
            finish(error: nil)
            return
        }
        lock.lock()
        samples.append(contentsOf: convert(pcm))
        lock.unlock()
    }

    private func finish(error: Error?) {
        lock.lock()
        guard !finished, let next = continuation else {
            lock.unlock()
            return
        }
        finished = true
        continuation = nil
        let result = samples
        synthesizer = nil
        lock.unlock()
        if let error { next.resume(throwing: error) } else { next.resume(returning: result) }
    }

    /// With the lock held.
    private func convert(_ input: AVAudioPCMBuffer) -> [Float] {
        if converter == nil || converter?.inputFormat != input.format {
            converter = AVAudioConverter(from: input.format, to: Self.target)
        }
        guard let converter else { return [] }
        let ratio = Self.target.sampleRate / input.format.sampleRate
        let capacity = AVAudioFrameCount(Double(input.frameLength) * ratio) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: Self.target, frameCapacity: capacity) else { return [] }
        var supplied = false
        var failure: NSError?
        let status = converter.convert(to: output, error: &failure) { _, inputStatus in
            if supplied {
                inputStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return input
        }
        guard status != .error, let channel = output.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
    }
}
