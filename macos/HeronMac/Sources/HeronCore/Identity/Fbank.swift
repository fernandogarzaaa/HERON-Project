import Foundation

/// WeSpeaker's front end for the voice model (docs/spikes/agent-link-identity.md, "Chosen models"): Kaldi fbank with 80
/// mel bins, 25 ms windows every 10 ms, no dither, a Hamming window, on 16 kHz samples scaled to 16-bit range, followed by
/// per-utterance mean normalisation. It follows `torchaudio.compliance.kaldi.fbank` step by step (DC removal,
/// pre-emphasis 0.97, 512-point FFT, power spectrum, mel banks from 20 Hz to Nyquist, log with a float epsilon floor), so
/// the converted Core ML model sees what it saw in Python. `FbankTests` checks it against the Python reference.
public enum KaldiFbank {
    public static let sampleRate = 16_000.0
    public static let melBins = 80
    static let windowSize = 400
    static let windowShift = 160
    static let paddedSize = 512
    static let preemphasis = 0.97
    static let lowFreq = 20.0
    /// `torch.finfo(torch.float32).eps`.
    static let epsilon = 1.1920929e-07

    /// Frames for `samples` (16 kHz mono, -1...1): `[T][80]`, mean-normalised over T. Empty when shorter than one window.
    public static func features(_ samples: [Float]) -> [[Float]] {
        let count = samples.count
        guard count >= windowSize else { return [] }
        let frames = 1 + (count - windowSize) / windowShift
        let window = hamming
        let banks = melBanks
        var out = [[Double]](repeating: [Double](repeating: 0, count: melBins), count: frames)
        var buffer = [Double](repeating: 0, count: paddedSize)
        var imag = [Double](repeating: 0, count: paddedSize)
        for f in 0..<frames {
            let base = f * windowShift
            var mean = 0.0
            for i in 0..<windowSize { mean += Double(samples[base + i]) * 32_768 }
            mean /= Double(windowSize)
            var frame = [Double](repeating: 0, count: windowSize)
            for i in 0..<windowSize { frame[i] = Double(samples[base + i]) * 32_768 - mean }
            // Pre-emphasis, with the first sample against itself as Kaldi does.
            for i in stride(from: windowSize - 1, to: 0, by: -1) { frame[i] -= preemphasis * frame[i - 1] }
            frame[0] -= preemphasis * frame[0]
            for i in 0..<paddedSize {
                buffer[i] = i < windowSize ? frame[i] * window[i] : 0
                imag[i] = 0
            }
            FFT.transform(real: &buffer, imag: &imag)
            var power = [Double](repeating: 0, count: paddedSize / 2 + 1)
            for k in 0...(paddedSize / 2) { power[k] = buffer[k] * buffer[k] + imag[k] * imag[k] }
            for m in 0..<melBins {
                var energy = 0.0
                let bank = banks[m]
                for k in 0..<bank.count where bank[k] != 0 { energy += bank[k] * power[k] }
                out[f][m] = log(max(energy, epsilon))
            }
        }
        // Per-utterance mean normalisation over time.
        var means = [Double](repeating: 0, count: melBins)
        for row in out { for m in 0..<melBins { means[m] += row[m] } }
        for m in 0..<melBins { means[m] /= Double(frames) }
        return out.map { row in (0..<melBins).map { Float(row[$0] - means[$0]) } }
    }

    /// `torch.hamming_window(400, periodic=False)`.
    static let hamming: [Double] = (0..<windowSize).map { 0.54 - 0.46 * cos(2 * Double.pi * Double($0) / Double(windowSize - 1)) }

    static func mel(_ hz: Double) -> Double { 1127 * log(1 + hz / 700) }

    /// Kaldi's triangular mel banks over the first 256 FFT bins; the Nyquist bin gets weight 0, as torchaudio pads it.
    static let melBanks: [[Double]] = {
        let fftBins = paddedSize / 2
        let binWidth = sampleRate / Double(paddedSize)
        let low = mel(lowFreq), high = mel(sampleRate / 2)
        let delta = (high - low) / Double(melBins + 1)
        return (0..<melBins).map { m in
            let left = low + Double(m) * delta, center = low + Double(m + 1) * delta, right = low + Double(m + 2) * delta
            var row = [Double](repeating: 0, count: fftBins + 1)
            for k in 0..<fftBins {
                let x = mel(binWidth * Double(k))
                let up = (x - left) / (center - left), down = (right - x) / (right - center)
                row[k] = max(0, min(up, down))
            }
            return row
        }
    }()
}

/// An in-place radix-2 complex FFT, enough for one 512-point frame at a time.
enum FFT {
    static func transform(real: inout [Double], imag: inout [Double]) {
        let n = real.count
        precondition(n > 0 && n & (n - 1) == 0, "FFT size must be a power of two")
        var j = 0
        for i in 1..<n {
            var bit = n >> 1
            while j & bit != 0 { j ^= bit; bit >>= 1 }
            j |= bit
            if i < j { real.swapAt(i, j); imag.swapAt(i, j) }
        }
        var length = 2
        while length <= n {
            let angle = -2 * Double.pi / Double(length)
            let wr = cos(angle), wi = sin(angle)
            var start = 0
            while start < n {
                var cr = 1.0, ci = 0.0
                for k in 0..<(length / 2) {
                    let a = start + k, b = a + length / 2
                    let tr = real[b] * cr - imag[b] * ci
                    let ti = real[b] * ci + imag[b] * cr
                    real[b] = real[a] - tr; imag[b] = imag[a] - ti
                    real[a] += tr; imag[a] += ti
                    let next = cr * wr - ci * wi
                    ci = cr * wi + ci * wr
                    cr = next
                }
                start += length
            }
            length <<= 1
        }
    }
}
